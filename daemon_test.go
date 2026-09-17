package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"testing"
	"time"
)

type observedEnforcement struct {
	policies []Policy
	fail     bool
}

func (f *observedEnforcement) Apply(p []Policy) error {
	if f.fail {
		return errors.New("firewall unavailable")
	}
	f.policies = p
	return nil
}

func TestFailedBreakPersistenceCannotUnlock(t *testing.T) {
	now := time.Date(2026, 9, 5, 12, 0, 0, 0, time.UTC)
	state := State{Config: Config{Mode: "blocklist", Hosts: []string{"example.com"}, Timezone: "UTC"}}
	if err := StartManual(&state, now, time.Hour); err != nil {
		t.Fatal(err)
	}
	fw := &observedEnforcement{}
	svc := service{state: state, firewall: fw, persist: func(State) error { return errors.New("disk full") }}
	if err := svc.reconcile(now, true); err != nil {
		t.Fatal(err)
	}
	result := svc.handle(request{Command: "break"}, now.Add(time.Second))
	if result.Error == "" {
		t.Fatal("break succeeded without durable state")
	}
	if len(fw.policies) != 1 || svc.state.Sessions[0].BreakUsed {
		t.Fatal("failed transaction unlocked or consumed the break")
	}
	svc.persist = func(s State) error { return saveJSON(filepath.Join(t.TempDir(), "state.json"), s) }
	result = svc.handle(request{Command: "break"}, now.Add(2*time.Second))
	if result.Error != "" {
		t.Fatal(result.Error)
	}
	if len(fw.policies) != 0 {
		t.Fatal("committed emergency break did not unlock")
	}
}

func TestScheduledBreakReloadAndRestart(t *testing.T) {
	now := instant(t, "2026-09-07T08:00:00Z")
	cfg := testConfig(Schedule{ID: "work", From: "2026-09-07T07:00:00Z", Until: "2026-09-07T09:00:00Z"})
	path := filepath.Join(t.TempDir(), "state.json")
	fw := &observedEnforcement{}
	svc := service{
		state: State{Config: cfg}, firewall: fw,
		persist: func(s State) error { return saveJSON(path, s) },
	}
	if result := svc.handle(request{Command: "break"}, now); result.Error != "" {
		t.Fatal(result.Error)
	}
	if len(fw.policies) != 0 {
		t.Fatal("daemon did not release scheduled restrictions")
	}
	cfg.Hosts = []string{"example.com"}
	if result := svc.handle(request{Command: "reload", Config: &cfg}, now.Add(time.Minute)); result.Error != "" {
		t.Fatal(result.Error)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := decodeStrict(data, &svc.state); err != nil {
		t.Fatal(err)
	}
	if err := svc.reconcile(now.Add(2*time.Minute), true); err != nil {
		t.Fatal(err)
	}
	if len(fw.policies) != 0 {
		t.Fatal("reload or restart cancelled the scheduled break")
	}
	if err := svc.reconcile(now.Add(3*time.Minute), true); err != nil {
		t.Fatal(err)
	}
	if len(fw.policies) != 1 || !slices.Contains(fw.policies[0].Hosts, "twitter.com") ||
		!slices.Contains(fw.policies[0].Hosts, "example.com") {
		t.Fatal("scheduled restrictions did not resume with old and new blocks")
	}
	if result := svc.handle(request{Command: "break"}, now.Add(4*time.Minute)); result.Error == "" {
		t.Fatal("reload or restart restored the scheduled allowance")
	}
}

func TestFailedEnforcementRetainsSessionAcrossRecovery(t *testing.T) {
	now := time.Date(2026, 9, 5, 12, 0, 0, 0, time.UTC)
	state := State{Config: Config{Mode: "blocklist", Hosts: []string{"example.com"}, Timezone: "UTC"}}
	fw := &observedEnforcement{}
	var durable State
	svc := service{state: state, firewall: fw, persist: func(s State) error { durable = cloneState(s); return nil }}
	if err := svc.reconcile(now, true); err != nil {
		t.Fatal(err)
	}
	fw.fail = true
	result := svc.handle(request{Command: "start", Duration: int64(time.Hour)}, now.Add(time.Second))
	if result.Error == "" {
		t.Fatal("firewall failure falsely reported success")
	}
	if len(durable.Sessions) != 1 {
		t.Fatal("committed session was discarded after firewall failure")
	}
	recovered := service{state: durable, firewall: &observedEnforcement{}, persist: func(State) error { return nil }}
	result = recovered.handle(request{Command: "start", Duration: int64(time.Minute)}, now.Add(2*time.Second))
	if result.Error == "" {
		t.Fatal("restart allowed replacing an active session with a shorter one")
	}
	if got := recovered.state.Sessions[0].End; !got.Equal(now.Add(time.Second + time.Hour)) {
		t.Fatalf("session deadline changed: %v", got)
	}
}

func TestNotificationActionStartsConfiguredDurableSessionOnce(t *testing.T) {
	manager, state, now := alertTestManager(t)
	state.Config.Alerts.SessionDuration = "7s"
	manager.Configure(state.Config, now)
	manager.sample = func(context.Context, int, Policy) (bool, error) { return true, nil }
	offer := offerFromTestSample(t, manager, state, now.Add(time.Minute))
	path := filepath.Join(t.TempDir(), "state.json")
	svc := service{
		state: state, alerts: manager, firewall: &observedEnforcement{},
		persist: func(s State) error { return saveJSON(path, s) },
	}
	clicked := now.Add(time.Minute + 2*time.Second)
	result := svc.handle(request{Command: "notification-start", AlertID: offer.ID, Duration: int64(24 * time.Hour)}, clicked)
	if result.Error != "" {
		t.Fatal(result.Error)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var persisted State
	if err := decodeStrict(data, &persisted); err != nil {
		t.Fatal(err)
	}
	if len(persisted.Sessions) != 1 || persisted.Sessions[0].Kind != "manual" || !persisted.Sessions[0].End.Equal(clicked.Add(7*time.Second)) {
		t.Fatalf("action did not durably start the displayed duration: %+v", persisted.Sessions)
	}
	if result := svc.handle(request{Command: "notification-start", AlertID: offer.ID}, clicked.Add(time.Second)); result.Error == "" {
		t.Fatal("reusing notification action changed the active session")
	}
	poll := svc.handle(request{Command: "notification-poll", Permission: "authorized", AcknowledgedID: offer.ID}, clicked.Add(2*time.Second))
	if poll.Alert != nil || !poll.AlertsClear {
		t.Fatal("active session left an actionable reminder")
	}
}

func TestNotificationActionPersistenceFailureDoesNotConsumeOffer(t *testing.T) {
	manager, state, now := alertTestManager(t)
	manager.sample = func(context.Context, int, Policy) (bool, error) { return true, nil }
	offer := offerFromTestSample(t, manager, state, now.Add(time.Minute))
	svc := service{
		state: state, alerts: manager, firewall: &observedEnforcement{},
		persist: func(State) error { return errors.New("disk full") },
	}
	clicked := now.Add(time.Minute + 2*time.Second)
	if result := svc.handle(request{Command: "notification-start", AlertID: offer.ID}, clicked); result.Error == "" {
		t.Fatal("action claimed success without durable session state")
	}
	if len(svc.state.Sessions) != 0 {
		t.Fatal("failed transaction changed active sessions")
	}
	if _, err := manager.Start(state, clicked, offer.ID); err != nil {
		t.Fatalf("failed commit consumed the offer: %v", err)
	}
}

func TestNotificationIgnorePausesSamplingAcrossReloadAndRestart(t *testing.T) {
	manager, state, now := alertTestManager(t)
	manager.sample = func(context.Context, int, Policy) (bool, error) { return true, nil }
	offer := offerFromTestSample(t, manager, state, now.Add(time.Minute))
	path := filepath.Join(t.TempDir(), "state.json")
	svc := service{
		state: state, alerts: manager, firewall: &observedEnforcement{},
		persist: func(s State) error { return saveJSON(path, s) },
	}
	clicked := now.Add(time.Minute + 2*time.Second)
	deadline := clicked.Add(time.Hour)
	result := svc.handle(request{Command: "notification-ignore", AlertID: offer.ID}, clicked)
	if result.Error != "" || !result.AlertsClear || result.Alerts.IgnoredUntil == nil || !result.Alerts.IgnoredUntil.Equal(deadline) {
		t.Fatalf("ignore failed to clear reminder and expose its deadline: %+v", result)
	}
	for _, command := range []string{"notification-ignore", "notification-start"} {
		if result := svc.handle(request{Command: command, AlertID: offer.ID}, clicked.Add(time.Second)); result.Error == "" {
			t.Fatalf("consumed reminder still accepted %s", command)
		}
	}
	cfg := state.Config
	cfg.Alerts = &AlertConfig{Enabled: true, Interval: "2h"}
	if result := svc.handle(request{Command: "reload", Config: &cfg}, clicked.Add(time.Minute)); result.Error != "" {
		t.Fatal(result.Error)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var restored State
	if err := decodeStrict(data, &restored); err != nil {
		t.Fatal(err)
	}
	manager = NewAlertManager(501)
	manager.Configure(restored.Config, clicked.Add(2*time.Minute))
	started := make(chan struct{}, 2)
	manager.sample = func(context.Context, int, Policy) (bool, error) {
		started <- struct{}{}
		return true, nil
	}
	svc.state, svc.alerts = restored, manager
	for _, at := range []time.Time{clicked.Add(2 * time.Minute), deadline.Add(-time.Nanosecond)} {
		result := svc.handle(request{Command: "notification-poll", Permission: "authorized"}, at)
		if result.Error != "" || result.Alert != nil || result.Alerts.LastCheck != nil ||
			result.Alerts.NextCheck == nil || !result.Alerts.NextCheck.Equal(deadline) || len(result.State.Sessions) != 0 {
			t.Fatalf("pause lost after reload/restart or created a session: %+v", result)
		}
		select {
		case <-started:
			t.Fatal("detector sampled before the ignore deadline")
		default:
		}
	}
	svc.handle(request{Command: "status"}, deadline)
	awaitAlertSample(t, manager)
	select {
	case <-started:
	default:
		t.Fatal("sampling did not resume at the one-hour boundary")
	}
	result = svc.handle(request{Command: "notification-poll", Permission: "authorized"}, deadline.Add(time.Second))
	if result.Error != "" || result.Alert == nil || result.Alerts.IgnoredUntil != nil {
		t.Fatalf("reminders did not resume after one hour: %+v", result)
	}
}

func TestNotificationIgnoreCannotBypassValidationOrPersistence(t *testing.T) {
	for _, failure := range []string{"wrong-id", "expired", "session", "persistence"} {
		t.Run(failure, func(t *testing.T) {
			manager, state, now := alertTestManager(t)
			manager.sample = func(context.Context, int, Policy) (bool, error) { return true, nil }
			offer := offerFromTestSample(t, manager, state, now.Add(time.Minute))
			clicked := now.Add(62 * time.Second)
			id := offer.ID
			switch failure {
			case "wrong-id":
				id = "not-the-offer"
			case "expired":
				clicked = now.Add(2 * time.Minute)
			case "session":
				if err := StartManual(&state, clicked, time.Hour); err != nil {
					t.Fatal(err)
				}
			}
			original := cloneState(state)
			fw := &observedEnforcement{}
			svc := service{
				state: state, alerts: manager, firewall: fw,
				persist: func(State) error {
					if failure == "persistence" {
						return errors.New("disk full")
					}
					return nil
				},
			}
			result := svc.handle(request{Command: "notification-ignore", AlertID: id}, clicked)
			if result.Error == "" || !svc.state.AlertsIgnoredUntil.IsZero() || !reflect.DeepEqual(svc.state.Sessions, original.Sessions) {
				t.Fatalf("rejected ignore changed state: %+v", result)
			}
			if failure == "session" && len(fw.policies) != 1 {
				t.Fatal("ignore loosened an active session")
			}
			if failure == "persistence" {
				if _, err := manager.Ignore(state, clicked, offer.ID); err != nil {
					t.Fatalf("failed persistence consumed the offer: %v", err)
				}
			}
			if failure == "expired" {
				awaitAlertSample(t, manager)
			}
		})
	}
}

func TestIgnoredAlertsDoNotSuppressScheduledEnforcement(t *testing.T) {
	manager, state, now := alertTestManager(t)
	state.AlertsIgnoredUntil = now.Add(time.Hour)
	state.Config.Schedules = []Schedule{{
		ID: "during-ignore", From: now.Add(time.Minute).Format(time.RFC3339),
		Until: now.Add(5 * time.Minute).Format(time.RFC3339),
	}}
	fw := &observedEnforcement{}
	svc := service{state: state, alerts: manager, firewall: fw, persist: func(State) error { return nil }}
	result := svc.handle(request{Command: "status"}, now.Add(time.Minute))
	if result.Error != "" || len(fw.policies) != 1 || len(result.State.Sessions) != 1 ||
		result.State.Sessions[0].Kind != "schedule" || result.Alerts.LastCheck != nil {
		t.Fatalf("ignored reminders affected scheduled enforcement: %+v", result)
	}
}

func TestReloadTightensActiveBlocklistDurablyWithoutResettingBreak(t *testing.T) {
	now := time.Date(2026, 9, 5, 12, 0, 0, 0, time.UTC)
	state := State{Config: Config{Mode: "blocklist", Hosts: []string{"example.com"}, Timezone: "UTC"}}
	if err := StartManual(&state, now, time.Hour); err != nil {
		t.Fatal(err)
	}
	if err := TakeBreak(&state, now.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	original := state.Sessions[0]
	cfg := state.Config
	cfg.Hosts = []string{"example.net"}
	cfg.DomainPF = &DomainPFConfig{Enabled: true, Exclude: []string{"example.com"}}
	// An older daemon may already have accepted these hosts without applying
	// them to the captured session. Reload must not depend on a config diff.
	state.Config = cfg
	path := filepath.Join(t.TempDir(), "state.json")
	svc := service{
		state: state, firewall: &observedEnforcement{},
		persist: func(s State) error { return saveJSON(path, s) },
	}
	reloaded := now.Add(2 * time.Minute)
	if result := svc.handle(request{Command: "reload", Config: &cfg}, reloaded); result.Error != "" {
		t.Fatal(result.Error)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var restored State
	if err := decodeStrict(data, &restored); err != nil {
		t.Fatal(err)
	}
	if len(ActivePolicies(restored, reloaded)) != 0 {
		t.Fatal("adding a block cancelled the emergency break")
	}
	active := ActivePolicies(restored, original.BreakUntil)
	if len(active) != 1 || !slices.Contains(active[0].Hosts, "example.com") || !slices.Contains(active[0].Hosts, "example.net") {
		t.Fatalf("resumed session did not preserve old and new blocks after restart: %+v", active)
	}
	if !reflect.DeepEqual(active[0].DomainPF, cfg.DomainPF) {
		t.Fatalf("reload did not apply domain PF enforcement to the active session: %+v", active[0].DomainPF)
	}
	got := restored.Sessions[0]
	if got.ID != original.ID || !got.Start.Equal(original.Start) || !got.End.Equal(original.End) ||
		got.BreakUsed != original.BreakUsed || !got.BreakUntil.Equal(original.BreakUntil) {
		t.Fatalf("reload changed session lifetime or emergency allowance: %+v", got)
	}
	svc.state = restored
	cfg.Hosts = []string{"example.com"}
	cfg.DomainPF = nil
	if result := svc.handle(request{Command: "reload", Config: &cfg}, original.BreakUntil); result.Error != "" {
		t.Fatal(result.Error)
	}
	active = ActivePolicies(svc.state, original.BreakUntil)
	if len(active) != 1 || !slices.Contains(active[0].Hosts, "example.net") {
		t.Fatal("removing a newly added block loosened the running session")
	}
	if active[0].DomainPF != nil {
		t.Fatal("domain PF enforcement did not follow the latest configuration")
	}
	if err := TakeBreak(&svc.state, original.BreakUntil); err == nil {
		t.Fatal("reload restored a consumed emergency break")
	}
}

func TestFailedReloadDoesNotChangeAcceptedRestrictions(t *testing.T) {
	now := time.Date(2026, 9, 5, 12, 0, 0, 0, time.UTC)
	state := State{Config: Config{Mode: "blocklist", Hosts: []string{"example.com"}, Timezone: "UTC"}}
	if err := StartManual(&state, now, time.Hour); err != nil {
		t.Fatal(err)
	}
	svc := service{
		state: state, firewall: &observedEnforcement{},
		persist: func(State) error { return errors.New("disk full") },
	}
	cfg := state.Config
	cfg.Hosts = []string{"example.net"}
	cfg.DomainPF = &DomainPFConfig{Enabled: true}
	result := svc.handle(request{Command: "reload", Config: &cfg}, now.Add(time.Second))
	if result.Error == "" {
		t.Fatal("reload succeeded without durable state")
	}
	active := ActivePolicies(svc.state, now.Add(time.Second))
	if len(active) != 1 || !slices.Equal(active[0].Hosts, []string{"example.com"}) ||
		active[0].DomainPF != nil || !slices.Equal(svc.state.Config.Hosts, []string{"example.com"}) {
		t.Fatal("failed reload changed accepted restrictions")
	}
}
