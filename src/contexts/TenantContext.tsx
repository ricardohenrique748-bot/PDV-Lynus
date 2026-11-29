import React, { createContext, useContext, useEffect, useState } from 'react';
import { Company, Branch, UserSystemRole } from '@/types/database.types';
import { useAuth } from './AuthContext';
import { supabase, isSupabaseConfigured, isDemoMode } from '@/lib/supabase';

interface TenantContextType {
  currentCompany: Company | null;
  currentBranch: Branch | null;
  currentRole: UserSystemRole;
  companies: Company[];
  branches: Branch[];
  setCurrentCompany: (company: Company) => void;
  setCurrentBranch: (branch: Branch) => void;
  isLoading: boolean;
}

interface Membership {
  company_id: string;
  role: UserSystemRole;
  default_branch_id: string | null;
  companies: Company;
}

const TenantContext = createContext<TenantContextType | undefined>(undefined);

// Empresa e filial padrão demonstrativas para inicialização
const DEV_DEFAULT_COMPANY: Company = {
  id: 'c1111111-1111-1111-1111-111111111111',
  plan_id: 'p1111111-1111-1111-1111-111111111111',
  name: 'Lynustech Comércio e Automação LTDA',
  trade_name: 'Lynustech Varejo & Tech',
  tax_id: '12.345.678/0001-90',
  state_registration: '123.456.789.000',
  city_registration: '98765432',
  tax_regime: 1, // Simples Nacional
  email: 'contato@lynustech.com.br',
  phone: '(11) 3456-7890',
  postal_code: '01310-100',
  street: 'Avenida Paulista',
  number: '1000',
  complement: 'Conjunto 501',
  neighborhood: 'Bela Vista',
  city_ibge_code: '3550308',
  city_name: 'São Paulo',
  state_code: 'SP',
  logo_url: null,
  subscription_status: 'ACTIVE',
  grace_period_days: 5,
  subscription_due_date: '2026-12-31',
  created_at: new Date().toISOString(),
};

const DEV_DEFAULT_BRANCH: Branch = {
  id: 'b1111111-1111-1111-1111-111111111111',
  company_id: DEV_DEFAULT_COMPANY.id,
  code: '001',
  name: 'Matriz - São Paulo Centro',
  tax_id: '12.345.678/0001-90',
  state_registration: '123.456.789.000',
  city_registration: '98765432',
  is_headquarters: true,
  postal_code: '01310-100',
  street: 'Avenida Paulista',
  number: '1000',
  neighborhood: 'Bela Vista',
  city_ibge_code: '3550308',
  city_name: 'São Paulo',
  state_code: 'SP',
  is_active: true,
  created_at: new Date().toISOString(),
};

export function TenantProvider({ children }: { children: React.ReactNode }) {
  const { user } = useAuth();
  // Empresa fictícia só no modo demonstração; em produção vem do banco
  const [currentCompany, setCurrentCompany] = useState<Company | null>(isDemoMode ? DEV_DEFAULT_COMPANY : null);
  const [currentBranch, setCurrentBranch] = useState<Branch | null>(isDemoMode ? DEV_DEFAULT_BRANCH : null);
  const [currentRole, setCurrentRole] = useState<UserSystemRole>(isDemoMode ? 'COMPANY_ADMIN' : 'SELLER');
  const [companies, setCompanies] = useState<Company[]>(isDemoMode ? [DEV_DEFAULT_COMPANY] : []);
  const [branches, setBranches] = useState<Branch[]>(isDemoMode ? [DEV_DEFAULT_BRANCH] : []);
  const [isLoading, setIsLoading] = useState(false);
  const [memberships, setMemberships] = useState<Membership[]>([]);

  useEffect(() => {
    if (!user) {
      if (!isDemoMode) {
        setCurrentCompany(null);
        setCurrentBranch(null);
        setCompanies([]);
        setBranches([]);
      }
      return;
    }

    if (!isSupabaseConfigured) {
      if (!isDemoMode) return;
      setCurrentCompany(DEV_DEFAULT_COMPANY);
      setCurrentBranch(DEV_DEFAULT_BRANCH);
      setCompanies([DEV_DEFAULT_COMPANY]);
      setBranches([DEV_DEFAULT_BRANCH]);
      return;
    }

    const fetchUserTenants = async () => {
      setIsLoading(true);
      try {
        const [{ data: userCompanies }, { data: me }] = await Promise.all([
          supabase
            .from('company_users')
            .select('company_id, role, default_branch_id, companies(*)')
            .eq('profile_id', user.id)
            .eq('is_active', true),
          supabase.from('profiles').select('current_company_id, current_branch_id').eq('id', user.id).maybeSingle(),
        ]);

        if (userCompanies && userCompanies.length > 0) {
          setMemberships(userCompanies as unknown as Membership[]);
          setCompanies(userCompanies.map((uc) => uc.companies).filter(Boolean) as unknown as Company[]);

          // Respeita a última empresa escolhida (salva no banco)
          const primary = userCompanies.find((uc) => uc.company_id === me?.current_company_id) ?? userCompanies[0];
          await activate(primary as unknown as Membership, me?.current_branch_id ?? null, false);
        } else {
          setMemberships([]);
          setCompanies([]);
          setCurrentCompany(null);
          setCurrentBranch(null);
          setBranches([]);
        }
      } catch (err) {
        console.error('Erro ao carregar empresas do usuário:', err);
      } finally {
        setIsLoading(false);
      }
    };

    fetchUserTenants();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user]);

  /** Ativa uma empresa: carrega filiais, cargo e informa o banco (RLS usa a empresa ativa). */
  const activate = async (m: Membership, preferredBranchId: string | null, persist: boolean) => {
    const { data: branchData } = await supabase
      .from('branches')
      .select('*')
      .eq('company_id', m.company_id)
      .eq('is_active', true);

    const list = (branchData ?? []) as Branch[];
    const branch =
      list.find((b) => b.id === preferredBranchId) ?? list.find((b) => b.id === m.default_branch_id) ?? list[0] ?? null;

    if (persist) {
      const { error } = await supabase.rpc('set_current_company', {
        p_company_id: m.company_id,
        p_branch_id: branch?.id ?? null,
      });
      if (error) throw error;
    }

    setCurrentCompany(m.companies);
    setCurrentRole(m.role);
    setBranches(list);
    setCurrentBranch(branch);
  };

  const selectCompany = (company: Company) => {
    if (!isSupabaseConfigured) {
      setCurrentCompany(company);
      return;
    }
    const m = memberships.find((x) => x.company_id === company.id);
    if (m) activate(m, null, true).catch((err) => console.error('Erro ao trocar de empresa:', err));
  };

  const selectBranch = (branch: Branch) => {
    setCurrentBranch(branch);
    if (isSupabaseConfigured && currentCompany) {
      supabase
        .rpc('set_current_company', { p_company_id: currentCompany.id, p_branch_id: branch.id })
        .then(({ error }) => error && console.error('Erro ao trocar de filial:', error));
    }
  };

  return (
    <TenantContext.Provider
      value={{
        currentCompany,
        currentBranch,
        currentRole,
        companies,
        branches,
        setCurrentCompany: selectCompany,
        setCurrentBranch: selectBranch,
        isLoading,
      }}
    >
      {children}
    </TenantContext.Provider>
  );
}

export function useTenant() {
  const context = useContext(TenantContext);
  if (!context) {
    throw new Error('useTenant must be used within a TenantProvider');
  }
  return context;
}

