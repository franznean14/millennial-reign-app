export interface ElderBootCheck {
  userId: string;
  privileges: readonly string[] | null;
  error: unknown;
}

/** Skip just the refresh covered by a successful boot read of this user/profile. */
export async function refreshElderPermission(
  userId: string,
  privileges: readonly string[] | null,
  bootCheck: ElderBootCheck | null,
  readElder: () => PromiseLike<{ data: unknown }>,
): Promise<boolean | undefined> {
  if (bootCheck?.userId === userId && bootCheck.privileges === privileges && !bootCheck.error) return;
  return !!(await readElder()).data;
}
