import { inject } from '@angular/core';
import { CanActivateFn, Router } from '@angular/router';
import { getDefaultRouteForRole, UserRole } from '../models/accounting.models';
import { SupabaseService } from '../services/supabase.service';

export const roleGuard = (allowedRoles: readonly UserRole[]): CanActivateFn => {
  return async () => {
    const supabase = inject(SupabaseService);
    const router = inject(Router);

    const profile = await supabase.getCurrentProfile();
    if (!profile) {
      return router.createUrlTree(['/login']);
    }

    if (!allowedRoles.includes(profile.role)) {
      return router.createUrlTree([getDefaultRouteForRole(profile.role)]);
    }

    return true;
  };
};

export const homeRedirectGuard: CanActivateFn = async () => {
  const supabase = inject(SupabaseService);
  const router = inject(Router);

  const profile = await supabase.getCurrentProfile();
  if (!profile) {
    return router.createUrlTree(['/login']);
  }

  return router.createUrlTree([getDefaultRouteForRole(profile.role)]);
};
