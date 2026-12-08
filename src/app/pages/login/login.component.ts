import { Component, inject, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { Router } from '@angular/router';
import { getDefaultRouteForRole } from '../../models/accounting.models';
import { SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-login',
  standalone: true,
  imports: [FormsModule],
  template: `
    <div class="min-h-screen flex items-center justify-center bg-slate-100 px-4">
      <div class="w-full max-w-md bg-white rounded-xl shadow-md p-8 border border-slate-200">
        <h1 class="text-2xl font-bold text-amber-600 mb-1">TasasCambiosDorado</h1>
        <p class="text-sm text-slate-500 mb-6">
          Inicia sesión para acceder a tu bandeja operativa
        </p>

        @if (errorMessage()) {
          <div class="mb-4 p-3 rounded-lg bg-red-50 border border-red-200 text-red-700 text-sm">
            {{ errorMessage() }}
          </div>
        }

        <form (ngSubmit)="onSubmit()" class="space-y-4">
          <div>
            <label for="login-email" class="block text-sm font-medium text-slate-700 mb-1">
              Correo
            </label>
            <input
              id="login-email"
              type="email"
              [(ngModel)]="email"
              name="email"
              required
              autocomplete="email"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 focus:outline-none focus:ring-2 focus:ring-amber-500"
            />
          </div>

          <div>
            <label for="login-password" class="block text-sm font-medium text-slate-700 mb-1">
              Contraseña
            </label>
            <input
              id="login-password"
              type="password"
              [(ngModel)]="password"
              name="password"
              required
              autocomplete="current-password"
              class="w-full rounded-lg border border-slate-300 px-3 py-2 focus:outline-none focus:ring-2 focus:ring-amber-500"
            />
          </div>

          <button
            type="submit"
            [disabled]="loading()"
            class="w-full bg-amber-600 hover:bg-amber-700 text-white font-semibold py-2.5 rounded-lg transition disabled:opacity-50"
          >
            {{ loading() ? 'Ingresando...' : 'Ingresar' }}
          </button>
        </form>
      </div>
    </div>
  `,
})
export class LoginComponent {
  private supabase = inject(SupabaseService);
  private router = inject(Router);

  email = '';
  password = '';
  readonly loading = signal(false);
  readonly errorMessage = signal('');

  async onSubmit(): Promise<void> {
    this.loading.set(true);
    this.errorMessage.set('');

    const { error } = await this.supabase.signIn(this.email.trim(), this.password);
    if (error) {
      this.loading.set(false);
      this.errorMessage.set(error.message);
      return;
    }

    const profile = await this.supabase.getCurrentProfile(true);
    this.loading.set(false);

    if (!profile) {
      this.errorMessage.set(
        'Sesión iniciada, pero no se encontró perfil en public.profiles. Contacta al administrador.'
      );
      return;
    }

    await this.router.navigate([getDefaultRouteForRole(profile.role)]);
  }
}
