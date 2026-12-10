import Home from "../page";

// Only the client-side app bootstrap. Do not add a session or data read here;
// the worker fetches this static HTML without any authentication.
export const dynamic = "force-static";

export default function PublicOfflineShell() {
  return <Home />;
}
