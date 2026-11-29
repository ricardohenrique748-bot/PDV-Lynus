-- Rode DEPOIS do SETUP_INICIAL.sql e de criar o usuário em Authentication → Users

-- ============================================================================
-- EMPRESA LYNUSTECH + VOCÊ COMO DONO DA PLATAFORMA
-- (CNPJ e cidade podem ser corrigidos depois em Configurações)
-- ============================================================================
DO $$
DECLARE
  v_user UUID;
BEGIN
  SELECT id INTO v_user FROM auth.users WHERE lower(email) = 'ricardoluz@lynustech.com.br';
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Usuário ricardoluz@lynustech.com.br não encontrado. Crie em Authentication → Users (neste projeto) e rode de novo';
  END IF;

  INSERT INTO profiles (id, full_name, email, is_superadmin)
  VALUES (v_user, 'Ricardo Luz', 'ricardoluz@lynustech.com.br', TRUE)
  ON CONFLICT (id) DO UPDATE SET is_superadmin = TRUE, full_name = 'Ricardo Luz';

  UPDATE profiles SET is_superadmin = FALSE WHERE id <> v_user;

  IF NOT EXISTS (SELECT 1 FROM company_users WHERE profile_id = v_user) THEN
    PERFORM platform_create_company(
      'Lynustech Comércio e Automação LTDA',  -- razão social
      'Lynustech',                            -- nome fantasia
      '00.000.000/0001-00',                   -- << CNPJ real
      '3550308',                              -- << código IBGE da cidade
      'São Paulo', 'SP',                      -- << cidade / UF
      'enterprise',
      'ricardoluz@lynustech.com.br',
      'Ricardo Luz'
    );
  END IF;

  -- A Lynustech é a dona da plataforma: não conta como cliente no painel SaaS
  UPDATE companies SET is_internal = TRUE
  WHERE id IN (SELECT company_id FROM company_users WHERE profile_id = v_user);
END $$;
