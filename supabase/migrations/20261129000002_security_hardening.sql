-- ============================================================================
-- Endurecimento de segurança (auditoria de 2026-11-29)
-- Corrige: perfis públicos, planos sem RLS, cliente alterando a própria
-- assinatura, escalada de cargo, ausência de controle por cargo, log de
-- auditoria editável, exclusão de documentos fiscais/vendas e search_path.
-- Requer a migração 20261129000001_protect_superadmin.sql.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Funções SECURITY DEFINER com search_path fixo
-- ----------------------------------------------------------------------------
ALTER FUNCTION get_auth_company_id() SET search_path = public;
ALTER FUNCTION is_superadmin()       SET search_path = public;
ALTER FUNCTION get_auth_user_role()  SET search_path = public;

-- Verifica se o usuário tem um dos cargos informados na empresa atual
CREATE OR REPLACE FUNCTION has_company_role(p_roles user_system_role[])
RETURNS BOOLEAN AS $$
BEGIN
    RETURN is_superadmin() OR COALESCE(get_auth_user_role() = ANY(p_roles), FALSE);
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- ----------------------------------------------------------------------------
-- 2. Perfis: deixam de ser públicos (LGPD)
--    Cada um vê o próprio perfil e os colegas da mesma empresa.
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "profiles_read_all" ON profiles;
DROP POLICY IF EXISTS "profiles_update_own" ON profiles;

CREATE POLICY "profiles_select" ON profiles FOR SELECT TO authenticated
    USING (
        id = auth.uid()
        OR is_superadmin()
        OR EXISTS (
            SELECT 1 FROM company_users cu
            WHERE cu.profile_id = profiles.id
              AND cu.company_id = get_auth_company_id()
        )
    );

CREATE POLICY "profiles_insert_own" ON profiles FOR INSERT TO authenticated
    WITH CHECK (id = auth.uid() OR is_superadmin());

-- is_superadmin continua protegido pelo trigger trg_protect_superadmin_flag
CREATE POLICY "profiles_update_own" ON profiles FOR UPDATE TO authenticated
    USING (id = auth.uid() OR is_superadmin())
    WITH CHECK (id = auth.uid() OR is_superadmin());

-- ----------------------------------------------------------------------------
-- 3. Planos: leitura para usuários logados, alteração só pelo superadmin
-- ----------------------------------------------------------------------------
ALTER TABLE platform_plans ENABLE ROW LEVEL SECURITY;

CREATE POLICY "plans_select" ON platform_plans FOR SELECT TO authenticated
    USING (TRUE);
CREATE POLICY "plans_write_superadmin" ON platform_plans FOR ALL TO authenticated
    USING (is_superadmin()) WITH CHECK (is_superadmin());

-- ----------------------------------------------------------------------------
-- 4. Empresas: cliente não altera plano/assinatura, não cria nem apaga empresa
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "company_isolation_companies" ON companies;

CREATE POLICY "companies_select" ON companies FOR SELECT TO authenticated
    USING (id = get_auth_company_id() OR is_superadmin());
CREATE POLICY "companies_update_admin" ON companies FOR UPDATE TO authenticated
    USING ((id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])) OR is_superadmin())
    WITH CHECK ((id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])) OR is_superadmin());
CREATE POLICY "companies_insert_superadmin" ON companies FOR INSERT TO authenticated
    WITH CHECK (is_superadmin());
CREATE POLICY "companies_delete_superadmin" ON companies FOR DELETE TO authenticated
    USING (is_superadmin());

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
    OR NEW.tax_id                IS DISTINCT FROM OLD.tax_id THEN
        RAISE EXCEPTION 'Plano, assinatura e CNPJ só podem ser alterados pela Lynustech';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_protect_company_subscription ON companies;
CREATE TRIGGER trg_protect_company_subscription
    BEFORE UPDATE ON companies
    FOR EACH ROW EXECUTE FUNCTION protect_company_subscription();

-- ----------------------------------------------------------------------------
-- 5. Usuários da empresa: só o administrador da empresa gerencia
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "company_users_isolation" ON company_users;

CREATE POLICY "company_users_select" ON company_users FOR SELECT TO authenticated
    USING (company_id = get_auth_company_id() OR profile_id = auth.uid() OR is_superadmin());
CREATE POLICY "company_users_write_admin" ON company_users FOR ALL TO authenticated
    USING ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])) OR is_superadmin())
    WITH CHECK (
        is_superadmin()
        OR (company_id = get_auth_company_id()
            AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])
            AND role <> 'SUPERADMIN')
    );

-- ----------------------------------------------------------------------------
-- 6. Áreas financeiras e fiscais: só cargos autorizados
-- ----------------------------------------------------------------------------
DO $$
DECLARE
    t TEXT;
    finance_roles TEXT := 'ARRAY[''COMPANY_ADMIN'',''MANAGER'',''FINANCIAL'',''ACCOUNTANT'']::user_system_role[]';
BEGIN
    FOREACH t IN ARRAY ARRAY['bank_accounts','accounts_payable','financial_transactions','chart_of_accounts','cost_centers']
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON %I', 'company_isolation_' || t, t);
    END LOOP;

    -- nomes antigos que não seguem o padrão acima
    DROP POLICY IF EXISTS "company_isolation_chart_accounts" ON chart_of_accounts;
    DROP POLICY IF EXISTS "company_isolation_financial_tx" ON financial_transactions;

    FOREACH t IN ARRAY ARRAY['bank_accounts','accounts_payable','financial_transactions','chart_of_accounts','cost_centers']
    LOOP
        EXECUTE format(
            'CREATE POLICY %I ON %I FOR ALL TO authenticated
               USING ((company_id = get_auth_company_id() AND has_company_role(%s)) OR is_superadmin())
               WITH CHECK ((company_id = get_auth_company_id() AND has_company_role(%s)) OR is_superadmin())',
            'finance_only_' || t, t, finance_roles, finance_roles);
    END LOOP;
END $$;

-- Contas a receber: o caixa pode lançar (venda a prazo), mas só o financeiro consulta/altera
DROP POLICY IF EXISTS "company_isolation_accounts_receivable" ON accounts_receivable;
CREATE POLICY "receivable_insert_company" ON accounts_receivable FOR INSERT TO authenticated
    WITH CHECK (company_id = get_auth_company_id() OR is_superadmin());
CREATE POLICY "receivable_finance" ON accounts_receivable FOR ALL TO authenticated
    USING ((company_id = get_auth_company_id()
            AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','SUPERVISOR','FINANCIAL','ACCOUNTANT']::user_system_role[]))
           OR is_superadmin())
    WITH CHECK ((company_id = get_auth_company_id()
            AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','SUPERVISOR','FINANCIAL','ACCOUNTANT']::user_system_role[]))
           OR is_superadmin());

-- Configuração fiscal (token CSC, certificado): só administrador, gerente e contador
DROP POLICY IF EXISTS "company_isolation_fiscal_configs" ON branch_fiscal_configs;
CREATE POLICY "fiscal_configs_restricted" ON branch_fiscal_configs FOR ALL TO authenticated
    USING ((company_id = get_auth_company_id()
            AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','ACCOUNTANT']::user_system_role[]))
           OR is_superadmin())
    WITH CHECK ((company_id = get_auth_company_id()
            AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','ACCOUNTANT']::user_system_role[]))
           OR is_superadmin());

-- ----------------------------------------------------------------------------
-- 7. Vendas, caixa, estoque e documentos fiscais: sem exclusão
--    (cancelamento deve ser feito por status, mantendo o histórico)
-- ----------------------------------------------------------------------------
DO $$
DECLARE
    rec RECORD;
BEGIN
    FOR rec IN
        SELECT * FROM (VALUES
            ('sales',                'company_isolation_sales'),
            ('sale_items',           'company_isolation_sale_items'),
            ('sale_payments',        'company_isolation_sale_payments'),
            ('fiscal_documents',     'company_isolation_fiscal_documents'),
            ('cash_shifts',          'company_isolation_cash_shifts'),
            ('cash_shift_movements', 'company_isolation_cash_movements'),
            ('stock_movements',      'company_isolation_stock_movements')
        ) AS v(tbl, old_policy)
    LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON %I', rec.old_policy, rec.tbl);
        EXECUTE format(
            'CREATE POLICY %I ON %I FOR SELECT TO authenticated
               USING (company_id = get_auth_company_id() OR is_superadmin())',
            rec.tbl || '_select', rec.tbl);
        EXECUTE format(
            'CREATE POLICY %I ON %I FOR INSERT TO authenticated
               WITH CHECK (company_id = get_auth_company_id() OR is_superadmin())',
            rec.tbl || '_insert', rec.tbl);
        EXECUTE format(
            'CREATE POLICY %I ON %I FOR UPDATE TO authenticated
               USING (company_id = get_auth_company_id() OR is_superadmin())
               WITH CHECK (company_id = get_auth_company_id() OR is_superadmin())',
            rec.tbl || '_update', rec.tbl);
        -- Sem política de DELETE: ninguém apaga pelo app
    END LOOP;
END $$;

-- ----------------------------------------------------------------------------
-- 8. Log de auditoria realmente imutável
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS "company_isolation_audit_logs" ON audit_logs;

CREATE POLICY "audit_logs_select_managers" ON audit_logs FOR SELECT TO authenticated
    USING ((company_id = get_auth_company_id()
            AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER']::user_system_role[]))
           OR is_superadmin());
CREATE POLICY "audit_logs_insert_own" ON audit_logs FOR INSERT TO authenticated
    WITH CHECK (company_id = get_auth_company_id() AND user_id = auth.uid());

CREATE OR REPLACE FUNCTION block_audit_log_changes()
RETURNS TRIGGER AS $$
BEGIN
    -- Exceção: exclusão em cascata de uma empresa inteira (pedido de exclusão
    -- LGPD / encerramento de contrato), feita pelo superadmin ou pelo SQL Editor.
    IF TG_OP = 'DELETE' AND (auth.uid() IS NULL OR is_superadmin()) THEN
        RETURN OLD;
    END IF;
    RAISE EXCEPTION 'O log de auditoria não pode ser alterado nem apagado';
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_block_audit_log_changes ON audit_logs;
CREATE TRIGGER trg_block_audit_log_changes
    BEFORE UPDATE OR DELETE ON audit_logs
    FOR EACH ROW EXECUTE FUNCTION block_audit_log_changes();
