-- ============================================================================
-- ADDENDANCE — Migration 0005: APK Distribution Storage & Version Registry
-- Single public bucket for the common Employee APK; only admins may upload.
-- ============================================================================

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('employee-apk', 'employee-apk', true, 52428800, ARRAY['application/vnd.android.package-archive', 'application/octet-stream'])
ON CONFLICT (id) DO NOTHING;

-- Public read (download) for the common Employee APK only.
DROP POLICY IF EXISTS "employee_apk_public_read" ON storage.objects;
CREATE POLICY "employee_apk_public_read" ON storage.objects FOR SELECT TO public
  USING (bucket_id = 'employee-apk');

-- Only administrators of the organization may upload/replace/delete the APK.
DROP POLICY IF EXISTS "employee_apk_admin_insert" ON storage.objects;
CREATE POLICY "employee_apk_admin_insert" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'employee-apk' AND public.is_admin());

DROP POLICY IF EXISTS "employee_apk_admin_update" ON storage.objects;
CREATE POLICY "employee_apk_admin_update" ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'employee-apk' AND public.is_admin())
  WITH CHECK (bucket_id = 'employee-apk' AND public.is_admin());

DROP POLICY IF EXISTS "employee_apk_admin_delete" ON storage.objects;
CREATE POLICY "employee_apk_admin_delete" ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'employee-apk' AND public.is_admin());

-- Version registry (initial release; apk_url set after uploading the built APK)
INSERT INTO public.app_versions (platform, app_type, version_name, version_code, release_notes)
VALUES
  ('android', 'admin', '1.0.0', 1, 'Initial admin release'),
  ('android', 'employee', '1.0.0', 1, 'Initial employee release')
ON CONFLICT (platform, app_type, version_code) DO NOTHING;
