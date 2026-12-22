import { Component, computed, inject, OnInit } from '@angular/core';
import { Router, RouterLink, RouterLinkActive, RouterOutlet } from '@angular/router';
import { getRoleLabel, UserRole } from './models/accounting.models';
import { SupabaseService } from './services/supabase.service';

interface NavItem {
  label: string;
  path: string;
  roles: readonly UserRole[];
}

const NAV_ITEMS: readonly NavItem[] = [
  { label: 'Atención', path: '/atencion', roles: ['admin', 'atencion_cliente'] },
  { label: 'Operador Bs', path: '/operador-bs', roles: ['admin', 'operador_bs'] },
  { label: '💸 Caja', path: '/caja', roles: ['admin', 'operador_control'] },
  { label: '📊 Movimientos', path: '/movimientos', roles: ['admin', 'operador_control'] },
  { label: 'Cierre de Caja', path: '/cierre-caja', roles: ['admin', 'operador_control'] },
  { label: 'Cortes', path: '/cortes', roles: ['admin', 'operador_control'] },
  { label: 'Monedas', path: '/monedas', roles: ['admin', 'operador_control'] },
  {
    label: 'Rentabilidad',
    path: '/rentabilidad',
    roles: ['admin', 'operador_control', 'atencion_cliente'],
  },
  { label: 'Auditoría', path: '/audit', roles: ['admin'] },
  {
    label: 'Tasas',
    path: '/tasas',
    roles: ['admin', 'operador_control', 'atencion_cliente', 'operador_bs'],
  },
];

@Component({
  selector: 'app-root',
  standalone: true,
  imports: [RouterOutlet, RouterLink, RouterLinkActive],
  template: `
    @if (profile(); as userProfile) {
      <nav class="bg-white border-b border-slate-200 px-4 sm:px-6 py-3 sticky top-0 z-20">
        <div class="max-w-7xl mx-auto flex flex-wrap items-center justify-between gap-3">
          <div class="flex flex-wrap items-center gap-4 sm:gap-6">
            <span class="font-bold text-amber-600 text-lg tracking-tight">TasasCambiosDorado</span>

            <div class="flex flex-wrap items-center gap-1 sm:gap-2">
              @for (item of visibleNavItems(); track item.path) {
                <a
                  [routerLink]="item.path"
                  routerLinkActive="bg-amber-50 text-amber-700 font-semibold"
                  class="px-3 py-1.5 rounded-lg text-sm text-slate-600 hover:text-amber-700 hover:bg-slate-50 transition"
                >
                  {{ item.label }}
                </a>
              }
            </div>
          </div>

          <div class="flex items-center gap-3">
            <div class="text-right hidden sm:block">
              <p class="text-xs font-medium text-slate-700 leading-tight">
                {{ userProfile.full_name || userProfile.email }}
              </p>
              <span
                class="inline-block text-[11px] font-semibold px-2 py-0.5 rounded-full bg-amber-100 text-amber-800"
              >
                {{ roleLabel() }}
              </span>
            </div>

            <button
              type="button"
              (click)="logout()"
              class="text-sm font-medium text-slate-500 hover:text-red-600 px-2.5 py-1.5 rounded-lg hover:bg-red-50 transition"
            >
              Cerrar sesión
            </button>
          </div>
        </div>
      </nav>
    }

    <main class="min-h-screen bg-slate-50">
      <router-outlet />
    </main>
  `,
})
export class AppComponent implements OnInit {
  private supabase = inject(SupabaseService);
  private router = inject(Router);

  readonly profile = this.supabase.currentProfile;

  readonly visibleNavItems = computed(() => {
    const current = this.profile();
    if (!current) {
      return [];
    }
    return NAV_ITEMS.filter((item) => item.roles.includes(current.role));
  });

  readonly roleLabel = computed(() => {
    const current = this.profile();
    return current ? getRoleLabel(current.role) : '';
  });

  async ngOnInit(): Promise<void> {
    await this.supabase.getCurrentProfile();
  }

  async logout(): Promise<void> {
    await this.supabase.signOut();
    await this.router.navigate(['/login']);
  }
}
