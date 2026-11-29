-- ============================================================================
-- Protege a flag profiles.is_superadmin
-- A política "profiles_update_own" permitia que qualquer usuário alterasse o
-- próprio perfil, inclusive is_superadmin, ganhando acesso a todas as empresas.
-- Este trigger impede que alguém que não seja superadmin altere essa coluna
-- (ou crie um perfil já marcado como superadmin).
-- Alterações feitas pelo SQL Editor do Supabase / service_role continuam permitidas.
-- ============================================================================

CREATE OR REPLACE FUNCTION protect_superadmin_flag()
RETURNS TRIGGER AS $$
BEGIN
    -- Sem usuário autenticado (SQL Editor, service_role, migrações): permitido
    IF auth.uid() IS NULL THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.is_superadmin IS TRUE AND NOT is_superadmin() THEN
            RAISE EXCEPTION 'Sem permissão para criar perfil superadmin';
        END IF;
    ELSIF NEW.is_superadmin IS DISTINCT FROM OLD.is_superadmin AND NOT is_superadmin() THEN
        RAISE EXCEPTION 'Sem permissão para alterar is_superadmin';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_protect_superadmin_flag ON profiles;
CREATE TRIGGER trg_protect_superadmin_flag
    BEFORE INSERT OR UPDATE ON profiles
    FOR EACH ROW EXECUTE FUNCTION protect_superadmin_flag();

-- ============================================================================
-- Definir o dono da plataforma (Lynustech).
-- Rode UMA VEZ no SQL Editor do Supabase, trocando pelo e-mail da sua conta:
--
--   UPDATE profiles SET is_superadmin = FALSE;
--   UPDATE profiles SET is_superadmin = TRUE WHERE email = 'SEU_EMAIL_AQUI';
-- ============================================================================
