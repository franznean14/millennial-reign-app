"use client";

import { useEffect, useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { FormModal } from "@/components/shared/FormModal";
import { CongregationForm } from "@/components/congregation/CongregationForm";
import type { Congregation } from "@/lib/db/congregations";
import { createSupabaseBrowserClient } from "@/lib/supabase/client";
import { studyBibleDarkClasses } from "@/lib/theme/study-bible-dark";
import { cn } from "@/lib/utils";

const blank: Congregation = {
  name: "", midweek_day: 3, midweek_start: "19:00",
  weekend_day: 0, weekend_start: "10:00", meeting_duration_minutes: 105,
};
type MyGrant = { id: string; congregation_name: string; congregation_address: string; expires_at: string };
type AdditionalUnit = { id: string; congregation_name: string; congregation_address: string };
type AdminGrant = { id: string; congregation_name: string; recipient_email: string; expires_at: string };

function explanation(message?: string) {
  if (message?.includes("existing_membership_required")) return "Additional setup requires an existing non-guest congregation membership.";
  if (message?.includes("existing_membership")) return "This account already belongs to a congregation. Setup won’t move them.";
  if (message?.includes("existing_privileges")) return "The account has existing congregation privileges. Review those before setup.";
  if (message?.includes("duplicate_name")) return "A congregation with that name already exists.";
  if (message?.includes("account_not_found")) return "No existing account with that confirmed email was found.";
  if (message?.includes("already_pending")) return "This account already has a pending setup permission.";
  if (message?.includes("unavailable")) return "This setup permission is no longer available.";
  if (message?.includes("forbidden")) return "You don’t have permission to do that.";
  return "Couldn’t complete setup. Check your connection and try again.";
}

export function CongregationSetup({ admin, assigned }: { admin: boolean; assigned: boolean }) {
  const [open, setOpen] = useState(false);
  const [grant, setGrant] = useState<MyGrant | null>(null);
  const [additionalGrant, setAdditionalGrant] = useState<MyGrant | null>(null);
  const [additionalUnits, setAdditionalUnits] = useState<AdditionalUnit[]>([]);
  const [additionalEnabled, setAdditionalEnabled] = useState(false);
  const [additional, setAdditional] = useState(false);
  const [ownerAuthorized, setOwnerAuthorized] = useState(false);
  const [confirmAdditional, setConfirmAdditional] = useState<string | null>(null);
  const [pending, setPending] = useState<AdminGrant[]>([]);
  const [version, setVersion] = useState(0);
  const [email, setEmail] = useState("");
  const [verification, setVerification] = useState("");
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");

  useEffect(() => {
    let stopped = false;
    if (!assigned) {
      void (async () => {
        if (!navigator.onLine) return;
        const { data } = await createSupabaseBrowserClient().rpc("list_my_congregation_setup_grants");
        if (!stopped) setGrant((data?.[0] as MyGrant | undefined) ?? null);
      })();
    }
    return () => { stopped = true; };
  }, [assigned, version]);

  useEffect(() => {
    let stopped = false;
    setAdditionalGrant(null);
    setAdditionalUnits([]);
    setAdditionalEnabled(false);
    if (assigned || admin) void (async () => {
      if (!navigator.onLine) return;
      try {
        const client = createSupabaseBrowserClient();
        const [grants, units] = await Promise.all([
          client.rpc("list_my_additional_congregation_setup_grants"),
          client.rpc("list_my_additional_congregations"),
        ]);
        if (!stopped && !grants.error && !units.error) {
          setAdditionalEnabled(true);
          setAdditionalGrant((grants.data?.[0] as MyGrant | undefined) ?? null);
          setAdditionalUnits((units.data ?? []) as AdditionalUnit[]);
        }
      } catch { /* missing or unavailable backend: do not enable additional creation */ }
    })();
    return () => { stopped = true; };
  }, [assigned, admin, version]);

  useEffect(() => {
    let stopped = false;
    if (!admin) setOwnerAuthorized(false);
    if (admin) {
      void (async () => {
        if (!navigator.onLine) return;
        const { data, error } = await createSupabaseBrowserClient().rpc("list_pending_congregation_setup_grants");
        if (!stopped) {
          setOwnerAuthorized(!error);
          setPending(error ? [] : (data ?? []) as AdminGrant[]);
          if (error && open) setMessage(explanation(error.message));
        }
      })();
    }
    return () => { stopped = true; };
  }, [admin, open, version]);

  async function issue(input: Congregation) {
    if (busy || !ownerAuthorized || (additional && !additionalEnabled)) return;
    if (!email.trim() || !verification.trim() || !input.address?.trim()) {
      setMessage("Enter the account email, congregation address and verification reference.");
      return;
    }
    setBusy(true);
    setMessage("");
    try {
      const { error } = await createSupabaseBrowserClient().rpc(additional ? "issue_additional_congregation_setup_grant" : "issue_congregation_setup_grant", {
        recipient_email: email.trim(), unit_name: input.name.trim(),
        unit_address: input.address.trim(), verification_ref: verification.trim(),
        midweek_day: input.midweek_day, midweek_start: input.midweek_start,
        weekend_day: input.weekend_day, weekend_start: input.weekend_start,
      });
      if (error) setMessage(explanation(error.message));
      else {
        setMessage("Permission issued. The person can finish setup in CONG. No email was sent.");
        setEmail("");
        setVerification("");
        setVersion(v => v + 1);
      }
    } catch { setMessage(explanation()); }
    finally { setBusy(false); }
  }

  async function revoke(id: string) {
    if (busy) return;
    setBusy(true);
    try {
      const { data, error } = await createSupabaseBrowserClient().rpc("revoke_congregation_setup_grant", { grant_id: id });
      setMessage(error ? explanation(error.message) : data ? "Permission revoked." : "This permission is no longer pending.");
      setVersion(v => v + 1);
    } catch { setMessage(explanation()); }
    finally { setBusy(false); }
  }

  async function accept(id: string) {
    if (busy) return;
    setBusy(true);
    try {
      const { error } = await createSupabaseBrowserClient().rpc("accept_congregation_setup_grant", { grant_id: id });
      if (error) setMessage(explanation(error.message));
      else window.location.reload(); // rehydrate profile, nav and account-scoped reads together
    } catch { setMessage(explanation()); }
    finally { setBusy(false); }
  }

  async function acceptAdditional(id: string) {
    if (busy || !assigned || !additionalEnabled || additionalGrant?.id !== id) return;
    setBusy(true);
    setConfirmAdditional(null);
    try {
      const { data, error } = await createSupabaseBrowserClient().rpc("accept_additional_congregation_setup_grant", { grant_id: id });
      setMessage(error ? explanation(error.message) : data ? "New congregation created; your current membership stays unchanged." : "Creation was not confirmed. Refresh before retrying.");
      setVersion(v => v + 1);
    } catch { setMessage("Creation was not confirmed. Refresh before retrying."); }
    finally { setBusy(false); }
  }

  if (!ownerAuthorized && !grant && !additionalGrant && additionalUnits.length === 0) return null;

  return (
    <div className="space-y-3">
      {grant && !assigned && (
        <section className={cn("space-y-3 rounded-lg border p-4", studyBibleDarkClasses.card)}>
          <div>
            <h2 className="text-base font-semibold">Finish congregation setup</h2>
            <p className="mt-1 text-sm">{grant.congregation_name}</p>
            <p className={cn("text-sm", studyBibleDarkClasses.muted)}>{grant.congregation_address}</p>
          </div>
          <Button disabled={busy} onClick={() => void accept(grant.id)}>Create congregation</Button>
          {!open && message && <p role="status" className="text-sm">{message}</p>}
        </section>
      )}
      {assigned && additionalGrant && (
        <section className={cn("space-y-3 rounded-lg border p-4", studyBibleDarkClasses.card)}>
          <h2 className="text-base font-semibold">Create another congregation</h2>
          <p>{additionalGrant.congregation_name}</p>
          <p className={cn("text-sm", studyBibleDarkClasses.muted)}>{additionalGrant.congregation_address}</p>
          <p className="text-sm">One-time permission. Your current congregation and records remain unchanged.</p>
          <Button disabled={busy} onClick={() => setConfirmAdditional(additionalGrant.id)}>Review creation</Button>
          <FormModal open={confirmAdditional === additionalGrant.id}
            onOpenChange={next => { if (!next && !busy) setConfirmAdditional(null); }}
            title="Create this additional congregation?" description="This adds a separate setup membership. Full workspace switching is not enabled yet.">
            <div className="space-y-3"><p>{additionalGrant.congregation_name}</p>
              <Button disabled={busy} onClick={() => void acceptAdditional(additionalGrant.id)}>Confirm creation</Button>
            </div>
          </FormModal>
        </section>
      )}
      {additionalUnits.length > 0 && (
        <section className={cn("space-y-2 rounded-lg border p-4", studyBibleDarkClasses.card)}>
          <h2 className="text-base font-semibold">Additional congregations</h2>
          <p className={cn("text-sm", studyBibleDarkClasses.muted)}>Created separately. Full workspace switching is not yet available.</p>
          {additionalUnits.map(unit => <div key={unit.id}><p className="font-medium">{unit.congregation_name}</p><p className="text-sm">{unit.congregation_address}</p></div>)}
        </section>
      )}
      {!open && assigned && message && <p role="status" className="text-sm">{message}</p>}
      {ownerAuthorized && (
        <>
          <Button variant="outline" onClick={() => { setMessage(""); setOpen(true); }}>Congregation setup permissions</Button>
          <FormModal open={open} onOpenChange={next => { if (!busy) setOpen(next); }}
            title="Grant congregation setup" description="One verified congregation, one existing account, seven days.">
            <div className="grid gap-4">
              {additionalEnabled && <div className="grid gap-1">
                <Label htmlFor="setup-mode">Permission type</Label>
                <select id="setup-mode" className="rounded-md border bg-background p-2" value={additional ? "additional" : "first"} onChange={e => setAdditional(e.target.value === "additional")} disabled={busy}>
                  <option value="first">First congregation (unassigned account)</option>
                  <option value="additional">Additional congregation (keep current membership)</option>
                </select>
              </div>}
              <div className="grid gap-1">
                <Label htmlFor="setup-recipient">Account email</Label>
                <Input id="setup-recipient" type="email" value={email} onChange={e => setEmail(e.target.value)} disabled={busy} maxLength={254} autoComplete="off" />
              </div>
              <div className="grid gap-1">
                <Label htmlFor="setup-proof">Verification reference</Label>
                <Input id="setup-proof" value={verification} onChange={e => setVerification(e.target.value)} disabled={busy} maxLength={500} />
                <p className={cn("text-sm", studyBibleDarkClasses.muted)}>Record how you verified the congregation. Do not attach private records.</p>
              </div>
              {message && <p role="status" className="text-sm">{message}</p>}
              <CongregationForm key={version} initial={blank} canEdit busy={busy} onSubmit={issue} setupGrant />
              {pending.length > 0 && (
                <section className="space-y-2" aria-label="Pending setup permissions">
                  <h3 className="text-sm font-semibold">Pending permissions</h3>
                  {pending.map(item => (
                    <div key={item.id} className={cn("flex flex-wrap items-center justify-between gap-3 rounded-md border p-3", studyBibleDarkClasses.card)}>
                      <div className="min-w-0 break-words">
                        <div className="text-sm font-medium">{item.congregation_name}</div>
                        <div className={cn("text-sm", studyBibleDarkClasses.muted)}>{item.recipient_email}</div>
                      </div>
                      <Button variant="outline" size="sm" disabled={busy} onClick={() => void revoke(item.id)}>Revoke</Button>
                    </div>
                  ))}
                </section>
              )}
            </div>
          </FormModal>
        </>
      )}
    </div>
  );
}
