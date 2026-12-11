import { createClient } from '@supabase/supabase-js'

// Mac production Auth is exposed exclusively through the public HTTPS
// gateway. Never embed internal Supabase container/loopback addresses.
const supabaseBrowserUrl = 'https://api.vitaloop.today'
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY

function isPlaceholder(value) {
  if (!value) return true
  return value.includes('<') || value.includes('>') || value.includes('...') || value.toLowerCase().includes('placeholder')
}

function isValidSupabaseUrl(value) {
  return String(value || '').trim() === 'https://api.vitaloop.today'
}

function isValidSupabaseAnonKey(value) {
  const raw = String(value || '').trim()
  return raw.startsWith('eyJ') || raw.startsWith('sb_publishable_')
}

const hasUrl = isValidSupabaseUrl(supabaseBrowserUrl)
const hasAnonKey = Boolean(supabaseAnonKey && !isPlaceholder(supabaseAnonKey) && isValidSupabaseAnonKey(supabaseAnonKey))
export const hasSupabaseConfig = hasUrl && hasAnonKey

function createMissingConfigError() {
  return new Error('Supabase frontend config is invalid. Set valid VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY values.')
}

function createFallbackClient() {
  const makeResult = async () => ({ data: null, error: createMissingConfigError() })

  return {
    auth: {
      getSession: async () => ({ data: { session: null }, error: null }),
      getUser: async () => ({ data: { user: null }, error: null }),
      onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
      signInWithPassword: makeResult,
      signUp: makeResult,
      signInWithOAuth: makeResult,
      resetPasswordForEmail: makeResult,
      signOut: async () => ({ error: null }),
      exchangeCodeForSession: makeResult,
    },
    from: () => {
      throw createMissingConfigError()
    },
  }
}

export const supabase = hasSupabaseConfig
  ? createClient(supabaseBrowserUrl, supabaseAnonKey)
  : createFallbackClient()
