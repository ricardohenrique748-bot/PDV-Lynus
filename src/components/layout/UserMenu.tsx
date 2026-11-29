import React, { useEffect, useRef, useState } from 'react';
import { Link } from 'react-router-dom';
import { useAuth } from '@/contexts/AuthContext';
import { useTenant } from '@/contexts/TenantContext';
import { useTheme } from '@/contexts/ThemeContext';
import { cn } from '@/utils/cn';
import {
  Building2,
  BadgeCheck,
  Check,
  ChevronDown,
  GitBranch,
  LogOut,
  Moon,
  Printer,
  Settings,
  ShieldCheck,
  Sun,
  User,
  Users,
} from 'lucide-react';

const ROLE_LABELS: Record<string, string> = {
  SUPERADMIN: 'Superadmin SaaS',
  COMPANY_ADMIN: 'Administrador',
  MANAGER: 'Gerente',
  SUPERVISOR: 'Supervisor',
  CASHIER: 'Operador de Caixa',
  SELLER: 'Vendedor',
  FINANCIAL: 'Financeiro',
  STOCKIST: 'Estoquista',
  ACCOUNTANT: 'Contador',
};

const itemCls =
  'w-full flex items-center gap-3 px-3 py-2 rounded-lg text-xs font-medium text-slate-600 dark:text-slate-300 hover:bg-slate-50 dark:hover:bg-slate-800 hover:text-slate-900 dark:hover:text-slate-100 transition-colors text-left';

const sectionTitleCls = 'px-3 pt-2 pb-1 text-[10px] font-bold uppercase tracking-wider text-slate-400';

export function UserMenu() {
  const { profile, user, signOut } = useAuth();
  const { currentRole, currentCompany, currentBranch, companies, branches, setCurrentCompany, setCurrentBranch } =
    useTenant();
  const { theme, toggleTheme } = useTheme();
  const [isOpen, setIsOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!isOpen) return;
    const onClick = (e: MouseEvent) => {
      if (ref.current && !ref.current.contains(e.target as Node)) setIsOpen(false);
    };
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && setIsOpen(false);
    document.addEventListener('mousedown', onClick);
    document.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('mousedown', onClick);
      document.removeEventListener('keydown', onKey);
    };
  }, [isOpen]);

  const name = profile?.full_name || 'Operador';
  const email = profile?.email || user?.email || '';
  const roleLabel = ROLE_LABELS[currentRole] || currentRole;
  const close = () => setIsOpen(false);

  return (
    <div className="relative pl-1" ref={ref}>
      <button
        onClick={() => setIsOpen((v) => !v)}
        className="flex items-center gap-2 rounded-full xl:rounded-xl xl:pr-2 hover:bg-white/70 dark:hover:bg-slate-900/70 transition-colors"
        aria-haspopup="menu"
        aria-expanded={isOpen}
        title="Minha conta"
      >
        <div className="w-10 h-10 rounded-full bg-brand-100 text-brand-700 dark:bg-brand-900 dark:text-brand-200 flex items-center justify-center font-bold text-sm shrink-0 ring-4 ring-white dark:ring-slate-900 shadow-soft">
          {name.charAt(0) || <User className="w-4 h-4" />}
        </div>
        <div className="hidden xl:block text-left">
          <div className="flex items-center gap-1.5">
            <span className="text-xs font-bold text-slate-800 dark:text-slate-100 leading-tight truncate max-w-[140px]">
              {name}
            </span>
            {profile?.is_superadmin && <ShieldCheck className="w-3.5 h-3.5 text-brand-500" />}
          </div>
          <p className="text-[11px] text-slate-400 font-medium">{roleLabel}</p>
        </div>
        <ChevronDown
          className={cn('hidden xl:block w-4 h-4 text-slate-400 transition-transform', isOpen && 'rotate-180')}
        />
      </button>

      {isOpen && (
        <div
          role="menu"
          className="absolute right-0 mt-2 w-72 rounded-2xl bg-white dark:bg-slate-900 border border-slate-100 dark:border-slate-800 shadow-xl z-50 p-2"
        >
          {/* Identificação */}
          <div className="flex items-center gap-3 px-3 py-2.5">
            <div className="w-10 h-10 rounded-full bg-brand-100 text-brand-700 dark:bg-brand-900 dark:text-brand-200 flex items-center justify-center font-bold text-sm shrink-0">
              {name.charAt(0)}
            </div>
            <div className="min-w-0">
              <p className="text-sm font-bold text-slate-800 dark:text-slate-100 truncate">{name}</p>
              {email && <p className="text-[11px] text-slate-500 dark:text-slate-400 truncate">{email}</p>}
              <p className="text-[11px] font-semibold text-brand-600 dark:text-brand-300">{roleLabel}</p>
            </div>
          </div>

          {/* Empresa / filial atual (troca só aparece se houver mais de uma) */}
          {currentCompany && (
            <div className="mx-1 mb-1 rounded-xl bg-slate-50 dark:bg-slate-800/60 px-3 py-2 text-[11px] text-slate-600 dark:text-slate-300 space-y-0.5">
              <div className="flex items-center gap-1.5 font-semibold truncate">
                <Building2 className="w-3.5 h-3.5 shrink-0 text-slate-400" />
                <span className="truncate">{currentCompany.trade_name || currentCompany.name}</span>
              </div>
              <div className="flex items-center gap-1.5 truncate">
                <GitBranch className="w-3.5 h-3.5 shrink-0 text-slate-400" />
                <span className="truncate">{currentBranch?.name || 'Filial principal'}</span>
              </div>
            </div>
          )}

          {companies.length > 1 && (
            <>
              <div className={sectionTitleCls}>Trocar empresa</div>
              {companies.map((comp) => (
                <button
                  key={comp.id}
                  onClick={() => {
                    setCurrentCompany(comp);
                    close();
                  }}
                  className={itemCls}
                >
                  <Building2 className="w-4 h-4 text-slate-400" />
                  <span className="flex-1 truncate">{comp.trade_name || comp.name}</span>
                  {comp.id === currentCompany?.id && <Check className="w-4 h-4 text-brand-600" />}
                </button>
              ))}
            </>
          )}

          {branches.length > 1 && (
            <>
              <div className={sectionTitleCls}>Trocar filial</div>
              {branches.map((branch) => (
                <button
                  key={branch.id}
                  onClick={() => {
                    setCurrentBranch(branch);
                    close();
                  }}
                  className={itemCls}
                >
                  <GitBranch className="w-4 h-4 text-slate-400" />
                  <span className="flex-1 truncate">{branch.name}</span>
                  {branch.id === currentBranch?.id && <Check className="w-4 h-4 text-brand-600" />}
                </button>
              ))}
            </>
          )}

          <div className="border-t border-slate-100 dark:border-slate-800 my-1" />

          {/* Configurações */}
          <div className={sectionTitleCls}>Configurações</div>
          <Link to="/settings?tab=COMPANY" onClick={close} className={itemCls} role="menuitem">
            <Settings className="w-4 h-4 text-slate-400" />
            Dados da empresa
          </Link>
          <Link to="/settings?tab=USERS" onClick={close} className={itemCls} role="menuitem">
            <Users className="w-4 h-4 text-slate-400" />
            Usuários e permissões
          </Link>
          <Link to="/fiscal?tab=CERTIFICATE" onClick={close} className={itemCls} role="menuitem">
            <BadgeCheck className="w-4 h-4 text-slate-400" />
            <span className="flex-1">Certificado digital A1</span>
            <span className="text-[9px] font-bold uppercase px-1.5 py-0.5 rounded bg-brand-50 text-brand-700 dark:bg-brand-900/40 dark:text-brand-300">
              NF-e
            </span>
          </Link>
          <Link to="/settings?tab=PRINTERS" onClick={close} className={itemCls} role="menuitem">
            <Printer className="w-4 h-4 text-slate-400" />
            Impressão e PDV
          </Link>
          <button onClick={toggleTheme} className={itemCls} role="menuitem">
            {theme === 'dark' ? (
              <Sun className="w-4 h-4 text-amber-400" />
            ) : (
              <Moon className="w-4 h-4 text-slate-400" />
            )}
            {theme === 'dark' ? 'Modo claro' : 'Modo escuro'}
          </button>

          <div className="border-t border-slate-100 dark:border-slate-800 my-1" />

          <button
            onClick={() => {
              close();
              signOut();
            }}
            className={cn(itemCls, 'text-red-600 dark:text-red-400 hover:bg-red-50 dark:hover:bg-red-950/40 hover:text-red-700')}
            role="menuitem"
          >
            <LogOut className="w-4 h-4" />
            Sair do sistema
          </button>
        </div>
      )}
    </div>
  );
}
