// Foodieclicks Supabase client config — TEMPLATE.
// Copy the publishable key from the Supabase dashboard
// (Project Settings -> API Keys -> publishable/anon key) into the app build.
// The publishable key is safe to ship in the public client ONLY because RLS
// enforces access on every table. The service_role / secret key must NEVER
// appear in this repo, the client, or chat — Edge Function secrets only.
window.FOODIECLICKS_SUPABASE = {
  url: "https://tipjdwrkxhmbydqtpyeu.supabase.co",
  publishableKey: "REPLACE_WITH_PUBLISHABLE_KEY",
};
