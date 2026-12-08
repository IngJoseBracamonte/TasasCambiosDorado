import { inject } from '@angular/core';
import { CanActivateFn, Router } from '@angular/router';
import { SupabaseService } from '../services/supabase.service';

export const roleGuard = (allowedRoles: Array<'admin' | 'operador'>): CanActivateFn => {
  return async () => {
    const supabase = inject(SupabaseService);
    const router = inject(Router);

    const profile = await supabase.getCurrentProfile();
    if (!profile) {
      return router.createUrlTree(['/login']);
    }

    if (!allowedRoles.includes(profile.role)) {
      return router.createUrlTree(['/dashboard']);
    }

    return true;
  };
};
