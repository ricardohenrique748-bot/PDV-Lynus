import React, { useEffect, useState } from 'react';
import { Card, CardHeader, CardTitle, CardDescription } from '@/components/ui/Card';
import { Button } from '@/components/ui/Button';
import { Badge } from '@/components/ui/Badge';
import { formatCurrency, formatDate } from '@/utils/formatters';
import { supabase, isSupabaseConfigured } from '@/lib/supabase';
import { Shield, Plus, CheckCircle, AlertTriangle, RefreshCw } from 'lucide-react';

interface TenantRow {
  id: string;
  name: string;
  plan: string;
  users: number;
  maxUsers: number;
  price: number;
  status: string;
  due: string | null;
}

export function PlatformAdminPage() {
  const [tenants, setTenants] = useState<TenantRow[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  const load = async () => {
    if (!isSupabaseConfigured) {
      setTenants([]);
      setIsLoading(false);
      return;
    }
    setIsLoading(true);
    setError(null);
    try {
      const { data, error: err } = await supabase
        .from('companies')
        .select(
          'id, name, trade_name, subscription_status, subscription_due_date, platform_plans(name, max_users, monthly_price), company_users(count)'
        )
        .eq('is_internal', false) // a própria Lynustech não é cliente
        .order('name');
      if (err) throw err;

      setTenants(
        (data ?? []).map((c: any) => ({
          id: c.id,
          name: c.trade_name || c.name,
          plan: c.platform_plans?.name ?? '—',
          users: c.company_users?.[0]?.count ?? 0,
          maxUsers: c.platform_plans?.max_users ?? 0,
          price: Number(c.platform_plans?.monthly_price ?? 0),
          status: c.subscription_status ?? 'ACTIVE',
          due: c.subscription_due_date,
        }))
      );
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Erro ao carregar empresas.');
    } finally {
      setIsLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const active = tenants.filter((t) => t.status === 'ACTIVE');
  const pastDue = tenants.filter((t) => t.status !== 'ACTIVE');
  const mrr = active.reduce((a, t) => a + t.price, 0);

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4 pb-2 border-b border-slate-200 dark:border-slate-800">
        <div>
          <div className="flex items-center gap-2">
            <Shield className="w-5 h-5 text-brand-600" />
            <h2 className="text-xl md:text-2xl font-black text-slate-900 dark:text-slate-100 tracking-tight">
              Administração Global da Plataforma SaaS
            </h2>
          </div>
          <p className="text-xs text-slate-500 dark:text-slate-400 mt-0.5">
            Gestão de planos, licenciamento multiempresa e controle de mensalidades
          </p>
        </div>

        <div className="flex items-center gap-2">
          <Button variant="outline" size="sm" leftIcon={<RefreshCw className="w-4 h-4" />} onClick={load}>
            Atualizar
          </Button>
          <Button variant="primary" size="sm" leftIcon={<Plus className="w-4 h-4" />}>
            Cadastrar Nova Empresa (Tenant)
          </Button>
        </div>
      </div>

      {/* Métricas Globais da Plataforma */}
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
        <Card>
          <span className="text-xs font-bold uppercase text-slate-500">MRR (Receita Recorrente Mensal)</span>
          <div className="text-2xl font-black text-slate-900 dark:text-slate-100 mt-1">{formatCurrency(mrr)}</div>
        </Card>
        <Card>
          <span className="text-xs font-bold uppercase text-slate-500">Empresas Ativas</span>
          <div className="text-2xl font-black text-emerald-600 mt-1">
            {active.length} {active.length === 1 ? 'empresa' : 'empresas'}
          </div>
        </Card>
        <Card>
          <span className="text-xs font-bold uppercase text-slate-500">Inadimplência</span>
          <div className="text-2xl font-black text-amber-600 mt-1">
            {pastDue.length} {pastDue.length === 1 ? 'pendente' : 'pendentes'}
          </div>
        </Card>
      </div>

      {/* Tabela de Tenants */}
      <Card>
        <CardHeader>
          <div>
            <CardTitle>Empresas Clientes Cadastradas</CardTitle>
            <CardDescription>Visão geral de planos e status financeiro das assinaturas</CardDescription>
          </div>
        </CardHeader>

        <div className="overflow-x-auto">
          <table className="w-full text-left text-xs">
            <thead>
              <tr className="border-b border-slate-100 dark:border-slate-800 text-slate-400 uppercase font-semibold">
                <th className="pb-3">Empresa / Tenant</th>
                <th className="pb-3">Plano Contratado</th>
                <th className="pb-3 text-center">Usuários Ativos</th>
                <th className="pb-3 text-right">Mensalidade</th>
                <th className="pb-3">Vencimento</th>
                <th className="pb-3">Status Licença</th>
                <th className="pb-3 text-center">Ações</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-slate-100 dark:divide-slate-800">
              {(isLoading || error || tenants.length === 0) && (
                <tr>
                  <td colSpan={7} className={`py-8 text-center ${error ? 'text-red-500' : 'text-slate-400'}`}>
                    {isLoading ? 'Carregando empresas...' : error ? error : 'Nenhuma empresa cadastrada ainda.'}
                  </td>
                </tr>
              )}
              {!isLoading &&
                !error &&
                tenants.map((t) => (
                  <tr key={t.id} className="hover:bg-slate-50 dark:hover:bg-slate-800/40 transition-colors">
                    <td className="py-3 font-bold text-slate-900 dark:text-slate-100">{t.name}</td>
                    <td className="py-3">
                      <Badge variant="primary" size="sm">{t.plan}</Badge>
                    </td>
                    <td className="py-3 text-center font-mono text-slate-600 dark:text-slate-300">
                      {t.users} / {t.maxUsers}
                    </td>
                    <td className="py-3 text-right font-bold text-slate-900 dark:text-slate-100">
                      {formatCurrency(t.price)}
                    </td>
                    <td className="py-3 font-mono text-slate-500">{t.due ? formatDate(t.due) : '—'}</td>
                    <td className="py-3">
                      {t.status === 'ACTIVE' ? (
                        <Badge variant="success" size="sm">
                          <CheckCircle className="w-3 h-3" /> Ativa
                        </Badge>
                      ) : (
                        <Badge variant="danger" size="sm">
                          <AlertTriangle className="w-3 h-3" /> Inadimplente
                        </Badge>
                      )}
                    </td>
                    <td className="py-3 text-center">
                      <Button variant="ghost" size="sm" className="h-7 text-xs">
                        Gerenciar
                      </Button>
                    </td>
                  </tr>
                ))}
            </tbody>
          </table>
        </div>
      </Card>
    </div>
  );
}
