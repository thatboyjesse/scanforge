// Viewer settings. Safe to ship to browsers: only the public anon key goes here.
export const config = {
  brandName: 'ScanForge',

  // Public base URL of the `models` storage bucket. The viewer loads
  //   <modelsBase>/<org_id>/<job_id>/manifest.json   for   ?m=<org_id>/<job_id>
  modelsBase: '', // e.g. 'https://your-project.supabase.co/storage/v1/object/public/models'

  // View analytics (views, rotations, AR opens). Leave blank to disable.
  supabaseUrl: '',      // e.g. 'https://your-project.supabase.co'
  supabaseAnonKey: '',
};
