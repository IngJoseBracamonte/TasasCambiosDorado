import { Component, inject } from '@angular/core';
import { Router, RouterLink, RouterOutlet } from '@angular/router';
import { SupabaseService } from './services/supabase.service';

@Component({
  selector: 'app-root',
  standalone: true,
  imports: [RouterOutlet, RouterLink],
  template: `
    <nav class="bg-white border-b border-slate-200 px-6 py-3 flex items-center justify-between">
      <div class="flex items-center gap-6">
        <span class="font-bold text-amber-600 text-lg">TasasCambiosDorado</span>
        <a routerLink="/dashboard" class="text-sm text-slate-600 hover:text-amber-600">Dashboard</a>
        <a routerLink="/audit" class="text-sm text-slate-600 hover:text-amber-600">Auditoría</a>
      </div>
      <button
        (click)="logout()"
        class="text-sm text-slate-500 hover:text-red-600 transition"
      >
        Cerrar sesión
      </button>
    </nav>
    <router-outlet />
  `,
})
export class AppComponent {
  private supabase = inject(SupabaseService);
  private router = inject(Router);

  async logout() {
    await this.supabase.signOut();
    await this.router.navigate(['/login']);
  }
}
