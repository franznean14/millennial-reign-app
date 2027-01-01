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
type AdminGrant = { id: string; congregation_name: string; recipient_email: string; expires_at: string };

function explanation(message?: string) {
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
    if (admin && open) {
      void (async () => {
        if (!navigator.onLine) return;
        const { data, error } = await createSupabaseBrowserClient().rpc("list_pending_congregation_setup_grants");
        if (!stopped) {
          setPending((data ?? []) as AdminGrant[]);
          if (error) setMessage(explanation(error.message));
        }
      })();
    }
    return () => { stopped = true; };
  }, [admin, open, version]);

  async function issue(input: Congregation) {
    if (busy) return;
    if (!email.trim() || !verification.trim() || !input.address?.trim()) {
      setMessage("Enter the account email, congregation address and verification reference.");
      return;
    }
    setBusy(true);
    setMessage("");
    try {
      const { error } = await createSupabaseBrowserClient().rpc("issue_congregation_setup_grant", {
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

  if (!admin && (assigned || !grant)) return null;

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
      {admin && (
        <>
          <Button variant="outline" onClick={() => { setMessage(""); setOpen(true); }}>Congregation setup permissions</Button>
          <FormModal open={open} onOpenChange={next => { if (!busy) setOpen(next); }}
            title="Grant congregation setup" description="One verified congregation, one existing account, seven days.">
            <div className="grid gap-4">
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
