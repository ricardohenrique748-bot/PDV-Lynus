-- ============================================================================
-- Empresa interna (a própria Lynustech): usa o sistema, mas não é cliente.
-- Não aparece no painel SaaS nem entra no MRR / inadimplência.
-- ============================================================================
ALTER TABLE companies ADD COLUMN IF NOT EXISTS is_internal BOOLEAN NOT NULL DEFAULT FALSE;

-- Cliente não consegue se marcar como interno (fugir da cobrança)
CREATE OR REPLACE FUNCTION protect_company_subscription()
RETURNS TRIGGER AS $$
BEGIN
    IF auth.uid() IS NULL OR is_superadmin() THEN
        RETURN NEW;
    END IF;
    IF NEW.plan_id               IS DISTINCT FROM OLD.plan_id
    OR NEW.subscription_status   IS DISTINCT FROM OLD.subscription_status
    OR NEW.subscription_due_date IS DISTINCT FROM OLD.subscription_due_date
    OR NEW.grace_period_days     IS DISTINCT FROM OLD.grace_period_days
    OR NEW.tax_id                IS DISTINCT FROM OLD.tax_id
    OR NEW.is_internal           IS DISTINCT FROM OLD.is_internal THEN
        RAISE EXCEPTION 'Plano, assinatura e CNPJ só podem ser alterados pela Lynustech';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;
