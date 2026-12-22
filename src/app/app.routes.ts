import { Routes } from '@angular/router';
import { homeRedirectGuard, roleGuard } from './guards/role.guard';
import { AtencionComponent } from './pages/atencion/atencion.component';
import { AuditComponent } from './pages/audit/audit.component';
import { CajaComponent } from './pages/caja/caja.component';
import { CierreCajaComponent } from './pages/cierre-caja/cierre-caja.component';
import { CortesComponent } from './pages/cortes/cortes.component';
import { LoginComponent } from './pages/login/login.component';
import { MonedasComponent } from './pages/monedas/monedas.component';
import { MovimientosComponent } from './pages/movimientos/movimientos.component';
import { OperadorBsComponent } from './pages/operador-bs/operador-bs.component';
import { RentabilidadComponent } from './pages/rentabilidad/rentabilidad.component';
import { TasasComponent } from './pages/tasas/tasas.component';

export const routes: Routes = [
  { path: 'login', component: LoginComponent },
  {
    path: 'atencion',
    component: AtencionComponent,
    canActivate: [roleGuard(['admin', 'atencion_cliente'])],
  },
  {
    path: 'operador-bs',
    component: OperadorBsComponent,
    canActivate: [roleGuard(['admin', 'operador_bs'])],
  },
  {
    path: 'caja',
    component: CajaComponent,
    canActivate: [roleGuard(['admin', 'operador_control'])],
  },
  {
    path: 'movimientos',
    component: MovimientosComponent,
    canActivate: [roleGuard(['admin', 'operador_control'])],
  },
  {
    path: 'cierre-caja',
    component: CierreCajaComponent,
    canActivate: [roleGuard(['admin', 'operador_control'])],
  },
  {
    path: 'cortes',
    component: CortesComponent,
    canActivate: [roleGuard(['admin', 'operador_control'])],
  },
  {
    path: 'monedas',
    component: MonedasComponent,
    canActivate: [roleGuard(['admin', 'operador_control'])],
  },
  {
    path: 'rentabilidad',
    component: RentabilidadComponent,
    canActivate: [roleGuard(['admin', 'operador_control', 'atencion_cliente'])],
  },
  {
    path: 'audit',
    component: AuditComponent,
    canActivate: [roleGuard(['admin'])],
  },
  {
    path: 'tasas',
    component: TasasComponent,
    canActivate: [roleGuard(['admin', 'operador_control', 'atencion_cliente', 'operador_bs'])],
  },
  {
    path: '',
    pathMatch: 'full',
    canActivate: [homeRedirectGuard],
    component: LoginComponent,
  },
  { path: '**', redirectTo: '' },
];
