-- Recreate VITALOOP custom triggers on the Supabase-managed auth.users table.
-- PostgreSQL 17 supports CREATE OR REPLACE TRIGGER, making this idempotent.

SET ROLE postgres;

CREATE OR REPLACE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.provision_public_user_from_auth();

CREATE OR REPLACE TRIGGER on_auth_user_created_create_client
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_client();

CREATE OR REPLACE TRIGGER on_auth_user_created_create_subscription
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_subscription();

RESET ROLE;
