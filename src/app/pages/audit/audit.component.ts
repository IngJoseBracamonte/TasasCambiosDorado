import { Component, inject, OnInit, signal } from '@angular/core';
import { CommonModule } from '@angular/common';
import { AuditLog, SupabaseService } from '../../services/supabase.service';

@Component({
  selector: 'app-audit',
  standalone: true,
  imports: [CommonModule],
  template: `
    <div class="max-w-5xl mx-auto p-6">
      <div class="bg-white rounded-xl shadow overflow-hidden">
        <div class="px-6 py-4 border-b border-slate-200">
          <h2 class="text-xl font-bold text-slate-800">Historial y Auditoría</h2>
        </div>
        <div class="overflow-x-auto">
          <table class="w-full text-sm text-left">
            <thead class="bg-slate-50 text-slate-600">
              <tr>
                <th class="px-6 py-3">Fecha</th>
                <th class="px-6 py-3">Tabla</th>
                <th class="px-6 py-3">Acción</th>
                <th class="px-6 py-3">Usuario ID</th>
                <th class="px-6 py-3">Datos Nuevos</th>
              </tr>
            </thead>
            <tbody class="divide-y divide-slate-200">
              @for (log of logs(); track log.id) {
                <tr>
                  <td class="px-6 py-3 text-slate-500">{{ log.created_at | date: 'short' }}</td>
                  <td class="px-6 py-3 font-medium">{{ log.tabla }}</td>
                  <td class="px-6 py-3">{{ log.accion }}</td>
                  <td class="px-6 py-3 font-mono text-xs">{{ log.user_id }}</td>
                  <td class="px-6 py-3 font-mono text-xs">{{ log.datos_nuevos | json }}</td>
                </tr>
              }
            </tbody>
          </table>
        </div>
      </div>
    </div>
  `,
})
export class AuditComponent implements OnInit {
  private supabase = inject(SupabaseService);
  logs = signal<AuditLog[]>([]);

  async ngOnInit() {
    const { data } = await this.supabase.getAuditLogs();
    if (data) {
      this.logs.set(data as AuditLog[]);
    }
  }
}
