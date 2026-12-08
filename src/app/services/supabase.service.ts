import { Injectable } from '@angular/core';
import { createClient, SupabaseClient, User } from '@supabase/supabase-js';
import { environment } from '../../environments/environment';

export interface Profile {
  id: string;
  email: string;
  role: 'admin' | 'operador';
  full_name?: string;
}

export interface ExchangeRate {
  id?: string;
  currency_pair: string;
  base_rate: number;
  margin_percent: number;
  final_rate?: number;
  created_by?: string;
  created_at?: string;
}

export interface AuditLog {
  id: string;
  user_id: string;
  tabla: string;
  accion: string;
  datos_anteriores: Record<string, unknown> | null;
  datos_nuevos: Record<string, unknown> | null;
  created_at: string;
}

@Injectable({
  providedIn: 'root',
})
export class SupabaseService {
  private supabase: SupabaseClient;

  constructor() {
    this.supabase = createClient(environment.supabaseUrl, environment.supabaseAnonKey);
  }

  async signIn(email: string, password: string) {
    return this.supabase.auth.signInWithPassword({ email, password });
  }

  async signOut() {
    return this.supabase.auth.signOut();
  }

  async getCurrentUser(): Promise<User | null> {
    const { data } = await this.supabase.auth.getUser();
    return data.user;
  }

  async getCurrentProfile(): Promise<Profile | null> {
    const user = await this.getCurrentUser();
    if (!user) return null;

    const { data, error } = await this.supabase
      .from('profiles')
      .select('id, email, role, full_name')
      .eq('id', user.id)
      .single();

    if (error) return null;
    return data as Profile;
  }

  async getExchangeRates() {
    return this.supabase
      .from('exchange_rates')
      .select('*')
      .order('created_at', { ascending: false });
  }

  async createExchangeRate(rate: Pick<ExchangeRate, 'currency_pair' | 'base_rate' | 'margin_percent'>) {
    return this.supabase.from('exchange_rates').insert(rate).select().single();
  }

  async getAuditLogs() {
    return this.supabase
      .from('audit_logs')
      .select('*')
      .order('created_at', { ascending: false })
      .limit(100);
  }
}
