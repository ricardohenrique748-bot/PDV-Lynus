-- ============================================================================
-- LYNUS PDV · SaaS MULTIEMPRESA (complemento do schema)
-- 1. Troca de empresa ativa (usuário em mais de uma empresa)
-- 2. Perfil criado automaticamente no cadastro + aceite de convites
-- 3. company_id / branch_id / usuário preenchidos automaticamente
-- 4. Ajustes para compatibilidade com as telas (PDV, Financeiro, Estoque)
-- 5. Tabelas novas: compras (NF-e de entrada), notificações, convites,
--    configurações da empresa, cobranças da plataforma, pedidos LGPD
-- 6. Limites do plano (usuários e filiais)
-- 7. Cadastro de empresa pela plataforma (superadmin)
-- 8. Auditoria automática das tabelas sensíveis
-- 9. Storage (arquivos) isolado por empresa
-- Requer: 20261112000001, 20261129000001, 20261129000002
-- Pode ser executado mais de uma vez.
-- ============================================================================


-- ============================================================================
-- 1. EMPRESA ATIVA
-- ============================================================================
ALTER TABLE profiles ADD COLUMN IF NOT EXISTS current_company_id UUID REFERENCES companies(id) ON DELETE SET NULL;
ALTER TABLE profiles ADD COLUMN IF NOT EXISTS current_branch_id  UUID REFERENCES branches(id)  ON DELETE SET NULL;

-- Empresa ativa = a escolhida pelo usuário (se ele pertence a ela), senão a primeira.
-- O superadmin pode "entrar" em qualquer empresa para suporte.
CREATE OR REPLACE FUNCTION get_auth_company_id()
RETURNS UUID AS $$
DECLARE
    v_selected UUID;
    v_company  UUID;
BEGIN
    SELECT current_company_id INTO v_selected FROM public.profiles WHERE id = auth.uid();

    IF v_selected IS NOT NULL THEN
        IF EXISTS (SELECT 1 FROM public.company_users
                   WHERE profile_id = auth.uid() AND company_id = v_selected AND is_active = TRUE)
           OR EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_superadmin = TRUE) THEN
            RETURN v_selected;
        END IF;
    END IF;

    SELECT company_id INTO v_company
    FROM public.company_users
    WHERE profile_id = auth.uid() AND is_active = TRUE
    ORDER BY created_at ASC
    LIMIT 1;

    RETURN v_company;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- Filial ativa: escolhida > padrão do vínculo > matriz > primeira ativa
CREATE OR REPLACE FUNCTION get_auth_branch_id()
RETURNS UUID AS $$
DECLARE
    v_company UUID := get_auth_company_id();
    v_branch  UUID;
BEGIN
    IF v_company IS NULL THEN RETURN NULL; END IF;

    SELECT p.current_branch_id INTO v_branch
    FROM public.profiles p
    JOIN public.branches b ON b.id = p.current_branch_id AND b.company_id = v_company
    WHERE p.id = auth.uid();
    IF v_branch IS NOT NULL THEN RETURN v_branch; END IF;

    SELECT default_branch_id INTO v_branch
    FROM public.company_users
    WHERE profile_id = auth.uid() AND company_id = v_company AND default_branch_id IS NOT NULL
    LIMIT 1;
    IF v_branch IS NOT NULL THEN RETURN v_branch; END IF;

    SELECT id INTO v_branch
    FROM public.branches
    WHERE company_id = v_company AND is_active = TRUE
    ORDER BY is_headquarters DESC, created_at ASC
    LIMIT 1;
    RETURN v_branch;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- Chamado pelo app quando o usuário troca de empresa/filial
CREATE OR REPLACE FUNCTION set_current_company(p_company_id UUID, p_branch_id UUID DEFAULT NULL)
RETURNS VOID AS $$
BEGIN
    IF NOT is_superadmin() AND NOT EXISTS (
        SELECT 1 FROM public.company_users
        WHERE profile_id = auth.uid() AND company_id = p_company_id AND is_active = TRUE
    ) THEN
        RAISE EXCEPTION 'Você não tem acesso a esta empresa';
    END IF;

    IF p_branch_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.branches WHERE id = p_branch_id AND company_id = p_company_id
    ) THEN
        RAISE EXCEPTION 'Filial não pertence à empresa';
    END IF;

    UPDATE public.profiles
    SET current_company_id = p_company_id, current_branch_id = p_branch_id, updated_at = NOW()
    WHERE id = auth.uid();
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;


-- ============================================================================
-- 2. CONVITES + PERFIL AUTOMÁTICO NO CADASTRO
-- ============================================================================
CREATE TABLE IF NOT EXISTS user_invitations (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    branch_id UUID REFERENCES branches(id) ON DELETE SET NULL,
    email VARCHAR(150) NOT NULL,
    full_name VARCHAR(150),
    role user_system_role NOT NULL DEFAULT 'SELLER',
    invited_by UUID REFERENCES profiles(id),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT NOW() + INTERVAL '7 days',
    accepted_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT NOW()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_invitation_pending
    ON user_invitations(company_id, lower(email)) WHERE accepted_at IS NULL;

-- Liga um perfil às empresas que o convidaram
CREATE OR REPLACE FUNCTION accept_pending_invitations(p_profile_id UUID, p_email TEXT)
RETURNS VOID AS $$
DECLARE
    inv RECORD;
BEGIN
    FOR inv IN
        SELECT * FROM public.user_invitations
        WHERE lower(email) = lower(p_email) AND accepted_at IS NULL AND expires_at > NOW()
    LOOP
        INSERT INTO public.company_users (company_id, profile_id, default_branch_id, role)
        VALUES (inv.company_id, p_profile_id, inv.branch_id, inv.role)
        ON CONFLICT (company_id, profile_id) DO UPDATE SET is_active = TRUE, role = EXCLUDED.role;

        UPDATE public.user_invitations SET accepted_at = NOW() WHERE id = inv.id;
    END LOOP;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Todo usuário criado no Authentication ganha um perfil (nunca superadmin)
CREATE OR REPLACE FUNCTION handle_new_auth_user()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO public.profiles (id, full_name, email, is_superadmin)
    VALUES (
        NEW.id,
        COALESCE(NULLIF(NEW.raw_user_meta_data->>'full_name', ''), split_part(NEW.email, '@', 1)),
        NEW.email,
        FALSE
    )
    ON CONFLICT (id) DO NOTHING;

    PERFORM public.accept_pending_invitations(NEW.id, NEW.email);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
    AFTER INSERT ON auth.users
    FOR EACH ROW EXECUTE FUNCTION handle_new_auth_user();

-- Usuários que já existiam antes deste trigger
INSERT INTO profiles (id, full_name, email, is_superadmin)
SELECT u.id, COALESCE(NULLIF(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), u.email, FALSE
FROM auth.users u
WHERE u.email IS NOT NULL
ON CONFLICT (id) DO NOTHING;


-- ============================================================================
-- 3. PREENCHIMENTO AUTOMÁTICO DE EMPRESA, FILIAL E USUÁRIO
--    O app não precisa (e não consegue) escolher a empresa de outro cliente:
--    o banco preenche com a empresa ativa e o RLS barra qualquer outra.
-- ============================================================================
CREATE OR REPLACE FUNCTION set_tenant_company()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.company_id IS NULL THEN
        NEW.company_id := get_auth_company_id();
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION set_tenant_branch()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.branch_id IS NULL THEN
        NEW.branch_id := get_auth_branch_id();
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;


-- ============================================================================
-- 4. AJUSTES DE COMPATIBILIDADE COM AS TELAS
-- ============================================================================

-- Status "Orçamento" usado em Vendas/PDV
ALTER TYPE sale_status ADD VALUE IF NOT EXISTS 'QUOTE';

-- Produtos: NCM é preenchido depois, no módulo fiscal
ALTER TABLE products ALTER COLUMN ncm DROP NOT NULL;

-- Vendas
ALTER TABLE sales ADD COLUMN IF NOT EXISTS customer_name   VARCHAR(200);
ALTER TABLE sales ADD COLUMN IF NOT EXISTS payment_summary VARCHAR(100);
ALTER TABLE sales ADD COLUMN IF NOT EXISTS notes           TEXT;
ALTER TABLE sales ALTER COLUMN idempotency_key SET DEFAULT gen_random_uuid()::text;
ALTER TABLE sales ALTER COLUMN seller_id SET DEFAULT auth.uid();

ALTER TABLE sale_items ADD COLUMN IF NOT EXISTS product_name VARCHAR(255);
ALTER TABLE sale_items ALTER COLUMN unit_cost SET DEFAULT 0;
ALTER TABLE sale_items ALTER COLUMN cfop SET DEFAULT '5102';
ALTER TABLE sale_items ALTER COLUMN cst_csosn SET DEFAULT '102';
ALTER TABLE sale_items ALTER COLUMN ncm DROP NOT NULL;

ALTER TABLE sale_payments ALTER COLUMN net_amount DROP NOT NULL;

-- Estoque e caixa: usuário logado por padrão
ALTER TABLE stock_movements      ALTER COLUMN user_id SET DEFAULT auth.uid();
ALTER TABLE stock_movements      ALTER COLUMN unit_cost SET DEFAULT 0;
ALTER TABLE cash_shifts          ALTER COLUMN user_id SET DEFAULT auth.uid();
ALTER TABLE cash_shift_movements ALTER COLUMN user_id SET DEFAULT auth.uid();

-- Financeiro: a tela usa "Fornecedor/Cliente" em texto livre e não exige plano de contas
ALTER TABLE accounts_payable    ADD COLUMN IF NOT EXISTS party_name VARCHAR(200);
ALTER TABLE accounts_payable    ALTER COLUMN account_plan_id DROP NOT NULL;
ALTER TABLE accounts_payable    ALTER COLUMN issue_date SET DEFAULT CURRENT_DATE;
ALTER TABLE accounts_payable    ALTER COLUMN balance_due DROP NOT NULL;
ALTER TABLE accounts_receivable ADD COLUMN IF NOT EXISTS party_name VARCHAR(200);
ALTER TABLE accounts_receivable ALTER COLUMN account_plan_id DROP NOT NULL;
ALTER TABLE accounts_receivable ALTER COLUMN issue_date SET DEFAULT CURRENT_DATE;
ALTER TABLE accounts_receivable ALTER COLUMN balance_due DROP NOT NULL;
ALTER TABLE financial_transactions ALTER COLUMN bank_account_id DROP NOT NULL;

-- Clientes: consentimento (LGPD)
ALTER TABLE customers ADD COLUMN IF NOT EXISTS marketing_consent BOOLEAN DEFAULT FALSE;
ALTER TABLE customers ADD COLUMN IF NOT EXISTS consent_at        TIMESTAMPTZ;
ALTER TABLE customers ADD COLUMN IF NOT EXISTS notes             TEXT;


-- ============================================================================
-- 5. TABELAS NOVAS
-- ============================================================================

-- 5.1 Compras / NF-e de entrada (tela Compras & Fornecedores)
CREATE TABLE IF NOT EXISTS purchases (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    branch_id UUID NOT NULL REFERENCES branches(id) ON DELETE CASCADE,
    supplier_id UUID REFERENCES suppliers(id),
    supplier_name VARCHAR(200) NOT NULL,
    supplier_tax_id VARCHAR(18),
    nfe_number VARCHAR(20),
    nfe_series VARCHAR(5),
    access_key VARCHAR(44),
    issue_date DATE,
    status VARCHAR(20) NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'RECEIVED', 'CANCELED')),
    origin VARCHAR(10) NOT NULL DEFAULT 'MANUAL' CHECK (origin IN ('XML', 'MANUAL')),
    products_total NUMERIC(14,2) DEFAULT 0,
    freight_total NUMERIC(14,2) DEFAULT 0,
    discount_total NUMERIC(14,2) DEFAULT 0,
    total NUMERIC(14,2) NOT NULL DEFAULT 0,
    xml_storage_path TEXT,
    received_at TIMESTAMPTZ,
    created_by UUID REFERENCES profiles(id) DEFAULT auth.uid(),
    notes TEXT,
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_purchases_access_key ON purchases(company_id, access_key) WHERE access_key IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_purchases_company_date ON purchases(company_id, created_at DESC);

CREATE TABLE IF NOT EXISTS purchase_items (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    purchase_id UUID NOT NULL REFERENCES purchases(id) ON DELETE CASCADE,
    product_id UUID REFERENCES products(id),
    supplier_code VARCHAR(60),
    ean VARCHAR(50),
    description VARCHAR(255) NOT NULL,
    ncm VARCHAR(8),
    cfop VARCHAR(4),
    unit VARCHAR(6) DEFAULT 'UN',
    quantity NUMERIC(12,3) NOT NULL,
    unit_price NUMERIC(14,4) NOT NULL,
    total NUMERIC(14,2) NOT NULL,
    created_at TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_purchase_items_purchase ON purchase_items(purchase_id);

-- 5.2 Notificações (sino do cabeçalho). user_id nulo = todos da empresa
CREATE TABLE IF NOT EXISTS notifications (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    user_id UUID REFERENCES profiles(id) ON DELETE CASCADE,
    type VARCHAR(20) NOT NULL DEFAULT 'info' CHECK (type IN ('info', 'warning', 'success', 'finance')),
    title VARCHAR(150) NOT NULL,
    message TEXT,
    link VARCHAR(255),
    read_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_notifications_company_user ON notifications(company_id, user_id, created_at DESC);

-- 5.3 Configurações da empresa (impressoras, cupom, preferências)
CREATE TABLE IF NOT EXISTS company_settings (
    company_id UUID PRIMARY KEY REFERENCES companies(id) ON DELETE CASCADE,
    receipt_header TEXT,
    receipt_footer TEXT,
    printer_type VARCHAR(30) DEFAULT 'THERMAL_80MM',
    printer_enabled BOOLEAN DEFAULT TRUE,
    auto_print_receipt BOOLEAN DEFAULT TRUE,
    allow_negative_stock BOOLEAN DEFAULT FALSE,
    max_discount_percent NUMERIC(5,2) DEFAULT 10.00,
    preferences JSONB DEFAULT '{}'::jsonb,
    updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- 5.4 Cobranças da plataforma (mensalidades dos clientes · Wiven / manual)
CREATE TABLE IF NOT EXISTS subscription_payments (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    plan_id UUID REFERENCES platform_plans(id),
    reference_month DATE NOT NULL,
    amount NUMERIC(12,2) NOT NULL,
    due_date DATE NOT NULL,
    paid_at TIMESTAMPTZ,
    status VARCHAR(20) NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'PAID', 'OVERDUE', 'CANCELED', 'REFUNDED')),
    provider VARCHAR(30) DEFAULT 'MANUAL',
    provider_transaction_id VARCHAR(120),
    provider_payload JSONB,
    created_at TIMESTAMPTZ DEFAULT NOW()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_subscription_provider_tx
    ON subscription_payments(provider, provider_transaction_id) WHERE provider_transaction_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_subscription_company ON subscription_payments(company_id, reference_month DESC);

-- 5.5 Pedidos de titulares de dados (LGPD art. 18)
CREATE TABLE IF NOT EXISTS data_subject_requests (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    company_id UUID NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    customer_id UUID REFERENCES customers(id) ON DELETE SET NULL,
    requester_name VARCHAR(200) NOT NULL,
    requester_email VARCHAR(150),
    request_type VARCHAR(20) NOT NULL CHECK (request_type IN ('ACCESS', 'CORRECTION', 'DELETION', 'PORTABILITY', 'CONSENT_REVOKE')),
    status VARCHAR(20) NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'IN_PROGRESS', 'DONE', 'REJECTED')),
    details TEXT,
    response TEXT,
    handled_by UUID REFERENCES profiles(id),
    requested_at TIMESTAMPTZ DEFAULT NOW(),
    completed_at TIMESTAMPTZ
);

ALTER TABLE purchases             ENABLE ROW LEVEL SECURITY;
ALTER TABLE purchase_items        ENABLE ROW LEVEL SECURITY;
ALTER TABLE notifications         ENABLE ROW LEVEL SECURITY;
ALTER TABLE company_settings      ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscription_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE data_subject_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_invitations      ENABLE ROW LEVEL SECURITY;

-- Compras: empresa vê/lança/edita; ninguém apaga (cancela-se pelo status)
DROP POLICY IF EXISTS "purchases_select" ON purchases;
DROP POLICY IF EXISTS "purchases_insert" ON purchases;
DROP POLICY IF EXISTS "purchases_update" ON purchases;
CREATE POLICY "purchases_select" ON purchases FOR SELECT TO authenticated
    USING (company_id = get_auth_company_id() OR is_superadmin());
CREATE POLICY "purchases_insert" ON purchases FOR INSERT TO authenticated
    WITH CHECK (company_id = get_auth_company_id()
                AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','SUPERVISOR','STOCKIST','FINANCIAL']::user_system_role[]));
CREATE POLICY "purchases_update" ON purchases FOR UPDATE TO authenticated
    USING (company_id = get_auth_company_id()
           AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','SUPERVISOR','STOCKIST','FINANCIAL']::user_system_role[]))
    WITH CHECK (company_id = get_auth_company_id());

DROP POLICY IF EXISTS "purchase_items_all" ON purchase_items;
CREATE POLICY "purchase_items_all" ON purchase_items FOR ALL TO authenticated
    USING (company_id = get_auth_company_id() OR is_superadmin())
    WITH CHECK (company_id = get_auth_company_id()
                AND EXISTS (SELECT 1 FROM purchases p WHERE p.id = purchase_id AND p.company_id = purchase_items.company_id));

-- Notificações: cada um vê as suas e as gerais da empresa
DROP POLICY IF EXISTS "notifications_select" ON notifications;
DROP POLICY IF EXISTS "notifications_insert" ON notifications;
DROP POLICY IF EXISTS "notifications_update" ON notifications;
DROP POLICY IF EXISTS "notifications_delete" ON notifications;
CREATE POLICY "notifications_select" ON notifications FOR SELECT TO authenticated
    USING (company_id = get_auth_company_id() AND (user_id IS NULL OR user_id = auth.uid()));
CREATE POLICY "notifications_insert" ON notifications FOR INSERT TO authenticated
    WITH CHECK (company_id = get_auth_company_id());
CREATE POLICY "notifications_update" ON notifications FOR UPDATE TO authenticated
    USING (company_id = get_auth_company_id() AND (user_id IS NULL OR user_id = auth.uid()))
    WITH CHECK (company_id = get_auth_company_id());
CREATE POLICY "notifications_delete" ON notifications FOR DELETE TO authenticated
    USING (company_id = get_auth_company_id() AND user_id = auth.uid());

-- Configurações: todos leem, administrador/gerente altera
DROP POLICY IF EXISTS "company_settings_select" ON company_settings;
DROP POLICY IF EXISTS "company_settings_write" ON company_settings;
CREATE POLICY "company_settings_select" ON company_settings FOR SELECT TO authenticated
    USING (company_id = get_auth_company_id() OR is_superadmin());
CREATE POLICY "company_settings_write" ON company_settings FOR ALL TO authenticated
    USING ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER']::user_system_role[])) OR is_superadmin())
    WITH CHECK ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER']::user_system_role[])) OR is_superadmin());

-- Cobranças: o administrador do cliente só consulta; só a Lynustech altera
DROP POLICY IF EXISTS "subscription_payments_select" ON subscription_payments;
DROP POLICY IF EXISTS "subscription_payments_write" ON subscription_payments;
CREATE POLICY "subscription_payments_select" ON subscription_payments FOR SELECT TO authenticated
    USING ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN','FINANCIAL']::user_system_role[])) OR is_superadmin());
CREATE POLICY "subscription_payments_write" ON subscription_payments FOR ALL TO authenticated
    USING (is_superadmin()) WITH CHECK (is_superadmin());

-- Pedidos LGPD: administrador/gerente da empresa
DROP POLICY IF EXISTS "dsr_company_admin" ON data_subject_requests;
CREATE POLICY "dsr_company_admin" ON data_subject_requests FOR ALL TO authenticated
    USING ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER']::user_system_role[])) OR is_superadmin())
    WITH CHECK ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER']::user_system_role[])) OR is_superadmin());

-- Convites: administrador da empresa (nunca convida SUPERADMIN)
DROP POLICY IF EXISTS "invitations_admin" ON user_invitations;
CREATE POLICY "invitations_admin" ON user_invitations FOR ALL TO authenticated
    USING ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])) OR is_superadmin())
    WITH CHECK (is_superadmin()
                OR (company_id = get_auth_company_id()
                    AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])
                    AND role <> 'SUPERADMIN'));

-- Filiais: todos leem, só administrador cria/altera
DROP POLICY IF EXISTS "company_isolation_branches" ON branches;
DROP POLICY IF EXISTS "branches_select" ON branches;
DROP POLICY IF EXISTS "branches_write_admin" ON branches;
CREATE POLICY "branches_select" ON branches FOR SELECT TO authenticated
    USING (company_id = get_auth_company_id() OR is_superadmin());
CREATE POLICY "branches_write_admin" ON branches FOR ALL TO authenticated
    USING ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])) OR is_superadmin())
    WITH CHECK ((company_id = get_auth_company_id() AND has_company_role(ARRAY['COMPANY_ADMIN']::user_system_role[])) OR is_superadmin());


-- ============================================================================
-- 3b. TRIGGERS DE PREENCHIMENTO (aplicados a todas as tabelas da empresa)
-- ============================================================================
DO $$
DECLARE
    t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY[
        'branches','audit_logs','product_categories','product_brands','tax_rules','products',
        'branch_stock_balances','stock_movements','pos_terminals','cash_shifts','cash_shift_movements',
        'customers','sales','sale_items','sale_payments','chart_of_accounts','cost_centers',
        'bank_accounts','suppliers','accounts_payable','accounts_receivable','financial_transactions',
        'branch_fiscal_configs','fiscal_documents','purchases','purchase_items','notifications',
        'company_settings','data_subject_requests','user_invitations'
    ]
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS trg_set_tenant_company ON %I', t);
        EXECUTE format('CREATE TRIGGER trg_set_tenant_company BEFORE INSERT ON %I
                        FOR EACH ROW EXECUTE FUNCTION set_tenant_company()', t);
    END LOOP;

    FOREACH t IN ARRAY ARRAY[
        'stock_movements','pos_terminals','cash_shifts','sales','accounts_payable',
        'accounts_receivable','fiscal_documents','purchases','branch_stock_balances'
    ]
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS trg_set_tenant_branch ON %I', t);
        EXECUTE format('CREATE TRIGGER trg_set_tenant_branch BEFORE INSERT ON %I
                        FOR EACH ROW EXECUTE FUNCTION set_tenant_branch()', t);
    END LOOP;
END $$;


-- ============================================================================
-- 6. LIMITES DO PLANO
-- ============================================================================
CREATE OR REPLACE FUNCTION enforce_plan_limits()
RETURNS TRIGGER AS $$
DECLARE
    v_limit INT;
    v_count INT;
BEGIN
    IF auth.uid() IS NULL OR is_superadmin() THEN
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'company_users' THEN
        IF NEW.is_active IS NOT TRUE THEN RETURN NEW; END IF;
        SELECT p.max_users INTO v_limit FROM companies c JOIN platform_plans p ON p.id = c.plan_id WHERE c.id = NEW.company_id;
        SELECT COUNT(*) INTO v_count FROM company_users
        WHERE company_id = NEW.company_id AND is_active = TRUE AND id IS DISTINCT FROM NEW.id;
        IF v_limit IS NOT NULL AND v_count >= v_limit THEN
            RAISE EXCEPTION 'Limite de % usuários do seu plano atingido. Faça upgrade para adicionar mais.', v_limit;
        END IF;
    ELSIF TG_TABLE_NAME = 'branches' THEN
        IF NEW.is_active IS NOT TRUE THEN RETURN NEW; END IF;
        SELECT p.max_branches INTO v_limit FROM companies c JOIN platform_plans p ON p.id = c.plan_id WHERE c.id = NEW.company_id;
        SELECT COUNT(*) INTO v_count FROM branches
        WHERE company_id = NEW.company_id AND is_active = TRUE AND id IS DISTINCT FROM NEW.id;
        IF v_limit IS NOT NULL AND v_count >= v_limit THEN
            RAISE EXCEPTION 'Limite de % filiais do seu plano atingido. Faça upgrade para adicionar mais.', v_limit;
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DROP TRIGGER IF EXISTS trg_plan_limit_users ON company_users;
CREATE TRIGGER trg_plan_limit_users BEFORE INSERT OR UPDATE OF is_active ON company_users
    FOR EACH ROW EXECUTE FUNCTION enforce_plan_limits();
DROP TRIGGER IF EXISTS trg_plan_limit_branches ON branches;
CREATE TRIGGER trg_plan_limit_branches BEFORE INSERT OR UPDATE OF is_active ON branches
    FOR EACH ROW EXECUTE FUNCTION enforce_plan_limits();


-- ============================================================================
-- 7. CADASTRO DE EMPRESA PELA PLATAFORMA (botão "Cadastrar Nova Empresa")
--    Cria empresa + matriz + configurações. O administrador é ligado na hora
--    se já tiver conta; senão recebe um convite que vale no primeiro login.
-- ============================================================================
CREATE OR REPLACE FUNCTION platform_create_company(
    p_name TEXT,
    p_trade_name TEXT,
    p_tax_id TEXT,
    p_city_ibge_code TEXT,
    p_city_name TEXT,
    p_state_code TEXT,
    p_plan_slug TEXT,
    p_admin_email TEXT,
    p_admin_name TEXT DEFAULT NULL
) RETURNS UUID AS $$
DECLARE
    v_company UUID;
    v_branch  UUID;
    v_profile UUID;
    v_plan    UUID;
BEGIN
    IF auth.uid() IS NOT NULL AND NOT is_superadmin() THEN
        RAISE EXCEPTION 'Apenas a administração da plataforma pode cadastrar empresas';
    END IF;

    SELECT id INTO v_plan FROM platform_plans WHERE slug = p_plan_slug AND is_active = TRUE;
    IF v_plan IS NULL THEN
        RAISE EXCEPTION 'Plano "%" não encontrado', p_plan_slug;
    END IF;

    INSERT INTO companies (plan_id, name, trade_name, tax_id, city_ibge_code, city_name, state_code,
                           subscription_status, subscription_due_date)
    VALUES (v_plan, p_name, p_trade_name, p_tax_id, p_city_ibge_code, p_city_name, p_state_code,
            'ACTIVE', CURRENT_DATE + INTERVAL '30 days')
    RETURNING id INTO v_company;

    INSERT INTO branches (company_id, code, name, tax_id, is_headquarters, city_ibge_code, city_name, state_code)
    VALUES (v_company, '001', 'Matriz', p_tax_id, TRUE, p_city_ibge_code, p_city_name, p_state_code)
    RETURNING id INTO v_branch;

    INSERT INTO company_settings (company_id) VALUES (v_company) ON CONFLICT DO NOTHING;

    SELECT id INTO v_profile FROM profiles WHERE lower(email) = lower(p_admin_email);
    IF v_profile IS NOT NULL THEN
        INSERT INTO company_users (company_id, profile_id, default_branch_id, role)
        VALUES (v_company, v_profile, v_branch, 'COMPANY_ADMIN')
        ON CONFLICT (company_id, profile_id) DO NOTHING;
    ELSE
        INSERT INTO user_invitations (company_id, branch_id, email, full_name, role, invited_by)
        VALUES (v_company, v_branch, lower(p_admin_email), p_admin_name, 'COMPANY_ADMIN', auth.uid());
    END IF;

    RETURN v_company;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;


-- ============================================================================
-- 8. AUDITORIA AUTOMÁTICA (quem alterou o quê, e quando)
-- ============================================================================
CREATE OR REPLACE FUNCTION audit_row_change()
RETURNS TRIGGER AS $$
DECLARE
    v_old JSONB := CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN to_jsonb(OLD) END;
    v_new JSONB := CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN to_jsonb(NEW) END;
    v_row JSONB := COALESCE(v_new, v_old);
    v_company UUID;
BEGIN
    v_company := CASE WHEN TG_TABLE_NAME = 'companies' THEN (v_row->>'id')::uuid
                      ELSE (v_row->>'company_id')::uuid END;
    IF v_company IS NULL THEN
        RETURN COALESCE(NEW, OLD);
    END IF;

    BEGIN
        INSERT INTO public.audit_logs (company_id, user_id, entity_name, entity_id, action, old_data, new_data)
        VALUES (v_company, auth.uid(), TG_TABLE_NAME, COALESCE(v_row->>'id', ''), TG_OP, v_old, v_new);
    EXCEPTION WHEN foreign_key_violation THEN
        NULL; -- empresa sendo excluída (exclusão em cascata)
    END;

    RETURN COALESCE(NEW, OLD);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

DO $$
DECLARE
    t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY[
        'companies','company_users','customers','products','sales','bank_accounts',
        'accounts_payable','accounts_receivable','branch_fiscal_configs','purchases','data_subject_requests'
    ]
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS trg_audit ON %I', t);
        EXECUTE format('CREATE TRIGGER trg_audit AFTER INSERT OR UPDATE OR DELETE ON %I
                        FOR EACH ROW EXECUTE FUNCTION audit_row_change()', t);
    END LOOP;
END $$;


-- ============================================================================
-- 9. STORAGE (arquivos) — cada empresa só acessa a própria pasta: <company_id>/...
--    company-files: logos, XMLs de compra, anexos
--    fiscal-certificates: certificado A1 (somente admin/gerente/contador)
-- ============================================================================
INSERT INTO storage.buckets (id, name, public)
VALUES ('company-files', 'company-files', FALSE), ('fiscal-certificates', 'fiscal-certificates', FALSE)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "company_files_tenant" ON storage.objects;
CREATE POLICY "company_files_tenant" ON storage.objects FOR ALL TO authenticated
    USING (bucket_id = 'company-files'
           AND ((storage.foldername(name))[1] = get_auth_company_id()::text OR is_superadmin()))
    WITH CHECK (bucket_id = 'company-files'
           AND (storage.foldername(name))[1] = get_auth_company_id()::text);

DROP POLICY IF EXISTS "fiscal_certificates_tenant" ON storage.objects;
CREATE POLICY "fiscal_certificates_tenant" ON storage.objects FOR ALL TO authenticated
    USING (bucket_id = 'fiscal-certificates'
           AND (storage.foldername(name))[1] = get_auth_company_id()::text
           AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','ACCOUNTANT']::user_system_role[]))
    WITH CHECK (bucket_id = 'fiscal-certificates'
           AND (storage.foldername(name))[1] = get_auth_company_id()::text
           AND has_company_role(ARRAY['COMPANY_ADMIN','MANAGER','ACCOUNTANT']::user_system_role[]));
