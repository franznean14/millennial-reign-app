"use client";

import { createContext, useContext, useState, useEffect, useLayoutEffect, useRef, ReactNode } from 'react';
import { createSupabaseBrowserClient } from '@/lib/supabase/client';
import { computeMfaPasskeyRequired } from '@/lib/auth/mfa-passkey';
import {
  clearAppBootSession,
  hasCompletedAppBootSession,
  markAppBootSessionComplete,
} from '@/lib/app/boot-session';
import {
  clearCachedNavPermissions,
  deriveNavPermissions,
  readCachedNavPermissions,
  writeCachedNavPermissions,
  type NavPermissions,
} from '@/lib/app/nav-permissions-cache';
import { cacheGet } from '@/lib/offline/store';
import { bindOfflineIdentity, confirmOfflineMembership, lockOfflineIdentity, offlineIdentity } from '@/lib/offline/identity';

interface SPAContextType {
  currentSection: string;
  setCurrentSection: (section: string) => void;
  userPermissions: NavPermissions;
  onSectionChange: (section: string) => void;
  isAuthenticated: boolean;
  /** Session is AAL1 but verified WebAuthn MFA factors exist — user must complete passkey step. */
  mfaPasskeyRequired: boolean;
  refreshAuth: () => void;
  isAppReady: boolean;
  setContentLoading: (loading: boolean) => void;
  navigationStack: string[];
  pushNavigation: (section: string) => void;
  popNavigation: () => string | null;
}

const SPAContext = createContext<SPAContextType | undefined>(undefined);

const DEFAULT_NAV_PERMISSIONS: NavPermissions = {
  showCongregation: false,
  showBusiness: false,
};

export function SPAProvider({ children }: { children: ReactNode }) {
  const [currentSection, setCurrentSection] = useState('home'); // Default to home
  const [isAuthenticated, setIsAuthenticated] = useState(false);
  const [userPermissions, setUserPermissions] = useState<NavPermissions>(DEFAULT_NAV_PERMISSIONS);

  const applyNavPermissions = (userId: string, permissions: NavPermissions) => {
    setUserPermissions(permissions);
    writeCachedNavPermissions(userId, permissions);
  };
  
  // Loading states — full-screen boot only on true cold start (not PWA resume)
  const [authLoading, setAuthLoading] = useState(true);
  const [navigationLoading, setNavigationLoading] = useState(true);
  const [contentLoading, setContentLoading] = useState(true);
  const authInitializedRef = useRef(false);
  
  // Navigation stack for SPA back navigation
  const [navigationStack, setNavigationStack] = useState<string[]>(['home']);
  const [mfaPasskeyRequired, setMfaPasskeyRequired] = useState(false);

  const isAppReady = !authLoading && !navigationLoading && !contentLoading;

  const pushNavigation = (section: string) => {
    setNavigationStack(prev => [...prev, section]);
  };

  const popNavigation = () => {
    setNavigationStack(prev => {
      if (prev.length <= 1) return prev; // Don't pop the last item
      const newStack = [...prev];
      newStack.pop();
      return newStack;
    });
    
    // Get the previous section from the updated stack
    const updatedStack = navigationStack.slice(0, -1);
    const previousSection = updatedStack[updatedStack.length - 1];
    return previousSection || null;
  };

  const handleSectionChange = (section: string) => {
    // Map business subsections to main business section
    const mainSection = section.startsWith('business-') ? 'business' : section;
    setCurrentSection(section);
    pushNavigation(section);
    
    // Update URL without page reload
    const url = new URL(window.location.href);
    url.pathname = mainSection === 'home' ? '/' : `/${mainSection}`;
    window.history.pushState({}, '', url.toString());
  };

  const refreshAuth = () => {
    checkAuth({ silent: authInitializedRef.current });
  };

  const checkAuth = async (opts?: { silent?: boolean }) => {
    const silent = opts?.silent ?? false;
    try {
      if (!silent) setAuthLoading(true);
      const supabase = createSupabaseBrowserClient();
      const { data: { session }, error } = await supabase.auth.getSession();
      
      // Handle specific auth errors
      if (error) {
        console.error('Auth session error:', error);
        
        // If it's a refresh token error, clear the session and redirect to login
        if (error.message?.includes('Refresh Token') || error.message?.includes('Invalid Refresh Token')) {
          console.log('Refresh token invalid, clearing session...');
          lockOfflineIdentity();
          clearAppBootSession();
          clearCachedNavPermissions();
          await supabase.auth.signOut();
          setIsAuthenticated(false);
          setMfaPasskeyRequired(false);
          setUserPermissions({ showCongregation: false, showBusiness: false });
          // Redirect to login page
          window.location.href = '/login';
          return;
        }
      }
      
      if (session?.user) {
        if (!bindOfflineIdentity(session.user.id)) {
          setIsAuthenticated(false);
          window.location.reload();
          return;
        }
        setIsAuthenticated(true);

        const cachedNav = readCachedNavPermissions(session.user.id);
        if (cachedNav) {
          setUserPermissions(cachedNav);
        }

        const cachedProfile = await cacheGet<{
          id: string;
          role?: string | null;
          privileges?: string[] | null;
          congregation_id?: string | null;
        }>(`profile:${session.user.id}`).catch(() => null);
        if (cachedProfile?.id === session.user.id) {
          applyNavPermissions(session.user.id, deriveNavPermissions(cachedProfile));
        }

        const mfaPending = await computeMfaPasskeyRequired(supabase).catch(() => false);
        if (offlineIdentity()?.userId !== session.user.id) return;
        setMfaPasskeyRequired(mfaPending);

        // Check user permissions
        const { data: profile } = await supabase
          .from('profiles')
          .select('id, role, privileges, congregation_id')
          .eq('id', session.user.id)
          .single();

        if (offlineIdentity()?.userId !== session.user.id) return;
        if (profile?.id === session.user.id) {
          if (!confirmOfflineMembership(session.user.id, profile.congregation_id ?? null)) {
            setIsAuthenticated(false);
            window.location.reload();
            return;
          }
          applyNavPermissions(session.user.id, deriveNavPermissions(profile));
        }

        // If we just signed in from /login, reset to home and clean URL/state (skip until passkey MFA completes)
        if (typeof window !== 'undefined') {
          const path = window.location.pathname;
          if (!mfaPending && (path === '/login' || currentSection === 'login')) {
            setCurrentSection('home');
            setNavigationStack(['home']);
            const url = new URL(window.location.href);
            url.pathname = '/';
            window.history.replaceState({}, '', url.toString());
          }
        }
      } else {
        lockOfflineIdentity();
        setIsAuthenticated(false);
        setMfaPasskeyRequired(false);
        clearCachedNavPermissions();
        setUserPermissions({ showCongregation: false, showBusiness: false });
      }
    } catch (error) {
      console.error('Auth check error:', error);
      setIsAuthenticated(false);
      setMfaPasskeyRequired(false);
      clearCachedNavPermissions();
      setUserPermissions({ showCongregation: false, showBusiness: false });
    } finally {
      authInitializedRef.current = true;
      setAuthLoading(false);
    }
  };

  // PWA resume: skip blocking boot loader when this browser session already loaded once
  useLayoutEffect(() => {
    const cached = readCachedNavPermissions();
    if (cached) {
      setUserPermissions(cached);
    }
  }, []);

  useEffect(() => {
    if (!hasCompletedAppBootSession()) return;
    authInitializedRef.current = true;
    setAuthLoading(false);
    setNavigationLoading(false);
    setContentLoading(false);
  }, []);

  useEffect(() => {
    const resumed = hasCompletedAppBootSession();
    checkAuth({ silent: resumed });
  }, []);

  useEffect(() => {
    if (isAppReady) {
      markAppBootSessionComplete();
    }
  }, [isAppReady]);

  useEffect(() => {
    const onPageShow = (event: PageTransitionEvent) => {
      if (!event.persisted || !hasCompletedAppBootSession()) return;
      setAuthLoading(false);
      setNavigationLoading(false);
      setContentLoading(false);
    };
    window.addEventListener('pageshow', onPageShow);
    return () => window.removeEventListener('pageshow', onPageShow);
  }, []);

  // Set navigation as ready after auth check
  useEffect(() => {
    if (!authLoading) {
      setNavigationLoading(false);
    }
  }, [authLoading]);

  // Listen for auth state changes to handle token refresh failures
  useEffect(() => {
    const supabase = createSupabaseBrowserClient();
    
    const { data: { subscription } } = supabase.auth.onAuthStateChange(
      (event, session) => {
        if (event === 'SIGNED_OUT') {
          lockOfflineIdentity();
          setIsAuthenticated(false);
          clearAppBootSession();
          clearCachedNavPermissions();
          authInitializedRef.current = false;
          // Avoid calling auth helpers inside Supabase's auth event lock.
          setTimeout(() => void checkAuth({ silent: false }), 0);
          return;
        }

        if (
          event === 'TOKEN_REFRESHED' ||
          event === 'SIGNED_IN' ||
          event === 'MFA_CHALLENGE_VERIFIED'
        ) {
          if (session?.user && !bindOfflineIdentity(session.user.id)) {
            setIsAuthenticated(false);
            window.location.reload();
            return;
          }
          // Token refresh on resume must not replay the full-screen boot loader.
          setTimeout(() => void checkAuth({ silent: authInitializedRef.current }), 0);
        }
      }
    );

    return () => subscription.unsubscribe();
  }, []);

  // Derive current section from URL on first load and on history navigation
  useEffect(() => {
    const syncFromPath = () => {
      try {
        const path = typeof window !== 'undefined' ? window.location.pathname : '/';
        const seg = path === '/' ? 'home' : path.replace(/^\/+/, '').split('/')[0] || 'home';
        const allowed = new Set(['home','congregation','business','account']);
        if (allowed.has(seg) && seg !== currentSection) {
          setCurrentSection(seg);
        }
      } catch {}
    };
    syncFromPath();
    window.addEventListener('popstate', syncFromPath);
    return () => window.removeEventListener('popstate', syncFromPath);
  }, [currentSection]);

  const value: SPAContextType = {
    currentSection,
    setCurrentSection,
    userPermissions,
    onSectionChange: handleSectionChange,
    isAuthenticated,
    mfaPasskeyRequired,
    refreshAuth,
    isAppReady,
    setContentLoading,
    navigationStack,
    pushNavigation,
    popNavigation,
  };

  return (
    <SPAContext.Provider value={value}>
      {children}
    </SPAContext.Provider>
  );
}

export function useSPA() {
  const context = useContext(SPAContext);
  if (context === undefined) {
    throw new Error('useSPA must be used within a SPAProvider');
  }
  return context;
}



