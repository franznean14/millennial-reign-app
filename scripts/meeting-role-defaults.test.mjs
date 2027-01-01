import assert from 'node:assert/strict';
import { test } from 'node:test';
import { acceptProgramRoleSuggestion, planProgramRoles } from '../src/lib/congregation/meeting-role-defaults.ts';

const member = (id) => ({ kind: 'primary_member', id });
const visitor = (id) => ({ kind: 'verified_visitor', id });
const chosen = (candidate, revision=1) => ({ revision, selection: { kind: 'selected', candidate, origin: 'manual_override' } });
const row = (p, role) => planProgramRoles(p).find(x => x.role === role);
const alice = member('approved-a'), bob = member('approved-b'), carl = member('approved-c'), visitorSpeaker = visitor('external-verified-1');
const fixture = (kind='weekend') => ({
  kind,
  roles: { chairman: chosen(alice), public_talk_speaker: chosen(bob) },
  regularWatchtowerConductor: { revision: 4, candidate: carl },
  isApproved: (role, candidate) => ['approved-a','approved-b','approved-c'].includes(candidate.id),
});

test('weekend roles and three suggestions are present, not assigned automatically', () => {
  const p = fixture();
  const rows = planProgramRoles(p);
  assert.deepEqual(rows.map(r=>r.role), ['chairman','public_talk_speaker','watchtower_conductor','watchtower_reader','opening_prayer','closing_prayer']);
  assert.equal(row(p, 'opening_prayer').suggestion.candidate.id, alice.id);
  assert.equal(row(p, 'closing_prayer').suggestion.candidate.id, bob.id);
  assert.equal(row(p, 'watchtower_conductor').suggestion.candidate.id, carl.id);
  for (const role of ['opening_prayer','closing_prayer','watchtower_conductor']) {
    assert.equal(row(p, role).selection, null);
    assert.equal(row(p, role).reviewRequired, true);
  }
  assert.equal(row(p, 'watchtower_reader').suggestion, null);
});

test('midweek opening suggests chair, closing separately editable and manual', () => {
  const p = fixture('midweek');
  assert.deepEqual(planProgramRoles(p).map(r=>r.role),['chairman','opening_prayer','closing_prayer']);
  assert.equal(row(p, 'opening_prayer').suggestion.candidate.id, alice.id);
  assert.equal(row(p, 'closing_prayer').suggestion, null);
  assert.equal(row(p, 'closing_prayer').status, 'choose_manually');
});

test('explicit manual prayer and regular-conductor overrides survive source changes', () => {
  const p=fixture();
  p.roles.opening_prayer=chosen(carl,4);
  p.roles.closing_prayer=chosen(alice,4);
  p.roles.watchtower_conductor=chosen(bob,4);
  p.roles.chairman=chosen(bob,7);
  p.roles.public_talk_speaker=chosen(carl,8);
  p.regularWatchtowerConductor={revision:5,candidate:alice};
  for(const [role, expected] of [['opening_prayer',carl],['closing_prayer',alice],['watchtower_conductor',bob]]) {
    const r=row(p,role);
    assert.equal(r.selection.candidate.id,expected.id);
    assert.equal(r.status,'override_preserved');
    assert.equal(r.reviewRequired,false);
  }
});

test('previously accepted suggestion is not overwritten; any source revision change needs review', () => {
  const p=fixture();
  const shown=row(p,'opening_prayer').suggestion;
  const accepted=acceptProgramRoleSuggestion(p,'opening_prayer',shown);
  p.roles.opening_prayer={revision:2, selection:accepted};
  assert.equal(row(p,'opening_prayer').status,'reviewed_selection');
  p.roles.chairman=chosen(bob,3);
  let r=row(p,'opening_prayer');
  assert.equal(r.selection.candidate.id,alice.id);
  assert.equal(r.suggestion.candidate.id,bob.id);
  assert.equal(r.status,'default_changed_review_required');
  assert.equal(r.reviewRequired,true);
  assert.equal(acceptProgramRoleSuggestion(p,'opening_prayer',shown),null);
  p.roles.chairman=chosen(alice,5);
  r=row(p,'opening_prayer');
  assert.equal(r.suggestion.candidate.id,alice.id);
  assert.equal(r.status,'default_changed_review_required');
});

test('regular conductor change requires explicit override or reacceptance, not auto replacement', () => {
  const p=fixture();
  const suggestion=row(p,'watchtower_conductor').suggestion;
  p.roles.watchtower_conductor={revision:1,selection:acceptProgramRoleSuggestion(p,'watchtower_conductor',suggestion)};
  p.regularWatchtowerConductor={revision:8,candidate:alice};
  assert.equal(row(p,'watchtower_conductor').selection.candidate.id,carl.id);
  assert.equal(row(p,'watchtower_conductor').status,'default_changed_review_required');
});

test('verified speaker does not imply opening/closing prayer eligibility; manual role approval required', () => {
  const p=fixture();
  p.isApproved=(role,candidate) => role !== 'closing_prayer' && candidate.id===bob.id || candidate.id===alice.id && role==='chairman';
  assert.equal(row(p,'closing_prayer').suggestion,null);
  assert.equal(row(p,'closing_prayer').status,'source_not_approved');
  assert.equal(row(p,'opening_prayer').suggestion,null);
  assert.equal(row(p,'opening_prayer').status,'source_not_approved');
});

test('unknown visiting speaker remains placeholder, never a prayer candidate', () => {
  const p=fixture();
  p.roles.public_talk_speaker={revision:2,selection:{kind:'pending_visitor',localReference:'review-only placeholder'}};
  assert.equal(row(p,'public_talk_speaker').status,'visitor_review_required');
  assert.equal(row(p,'public_talk_speaker').reviewRequired,true);
  assert.equal(row(p,'closing_prayer').suggestion,null);
  assert.equal(row(p,'closing_prayer').status,'source_not_approved');
});

test('visitor ID can be suggested for closing only after separate role approval, never chairman', () => {
  const p=fixture();
  p.roles.public_talk_speaker=chosen(visitorSpeaker);
  p.isApproved=(role,candidate)=>candidate.kind==='verified_visitor' && role==='public_talk_speaker';
  assert.equal(row(p,'public_talk_speaker').status,'reviewed_selection');
  assert.equal(row(p,'closing_prayer').suggestion,null);
  p.isApproved=(role,candidate)=>candidate.kind==='verified_visitor';
  assert.equal(row(p,'closing_prayer').suggestion.candidate.kind,'verified_visitor');
  p.roles.chairman=chosen(visitorSpeaker);
  assert.equal(row(p,'chairman').status,'selection_not_approved');
  assert.equal(row(p,'opening_prayer').suggestion,null);
});

test('revoked eligible override flagged for review, no replacement is fabricated', () => {
  const p=fixture();
  p.roles.opening_prayer=chosen(carl);
  p.isApproved=(role,candidate)=>candidate.id===alice.id;
  const r=row(p,'opening_prayer');
  assert.equal(r.selection.candidate.id,carl.id);
  assert.equal(r.status,'selection_not_approved');
  assert.equal(r.reviewRequired,true);
  assert.equal(r.suggestion.candidate.id,alice.id);
});
