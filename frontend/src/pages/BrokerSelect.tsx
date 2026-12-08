import { BookOpen, ExternalLink, Info, Loader2 } from 'lucide-react'
import { useEffect, useState } from 'react'
import { Alert, AlertDescription, AlertTitle } from '@/components/ui/alert'
import { BrokerAuthSignOut } from '@/components/auth/BrokerAuthSignOut'
import { Button } from '@/components/ui/button'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card'
import { Label } from '@/components/ui/label'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { Input } from '@/components/ui/input'
import { useAuthStore } from '@/stores/authStore'

// All supported brokers with their display names and auth types
const allBrokers = [
  { id: 'fivepaisa', name: '5 Paisa', authType: 'totp' },
  { id: 'fivepaisaxts', name: '5 Paisa (XTS)', authType: 'totp' },
  { id: 'aliceblue', name: 'Alice Blue', authType: 'totp' },
  { id: 'angel', name: 'Angel One', authType: 'totp' },
  { id: 'arrow', name: 'Arrow', authType: 'oauth' },
  { id: 'compositedge', name: 'CompositEdge', authType: 'oauth' },
  { id: 'dhan', name: 'Dhan', authType: 'oauth' },
  { id: 'deltaexchange', name: 'Delta Exchange', authType: 'totp' },
  { id: 'indmoney', name: 'IndMoney', authType: 'totp' },
  { id: 'dhan_sandbox', name: 'Dhan (Sandbox)', authType: 'totp' },
  { id: 'definedge', name: 'Definedge', authType: 'totp' },
  { id: 'firstock', name: 'Firstock', authType: 'totp' },
  { id: 'flattrade', name: 'Flattrade', authType: 'oauth' },
  { id: 'motilal', name: 'Motilal Oswal', authType: 'totp' },
  { id: 'fyers', name: 'Fyers', authType: 'oauth' },
  { id: 'groww', name: 'Groww', authType: 'totp' },
  { id: 'hdfcsecurities', name: 'HDFC Securities', authType: 'oauth' },
  { id: 'hdfcsky', name: 'HDFC Sky', authType: 'oauth' },
  { id: 'ibulls', name: 'Ibulls', authType: 'totp' },
  { id: 'iifl', name: 'IIFL', authType: 'totp' },
  { id: 'iiflcapital', name: 'IIFL Capital', authType: 'oauth' },
  { id: 'jainamxts', name: 'JainamXts', authType: 'totp' },
  { id: 'kotak', name: 'Kotak Securities', authType: 'totp' },
  { id: 'mstock', name: 'mStock by Mirae Asset', authType: 'totp' },
  { id: 'nubra', name: 'Nubra', authType: 'totp' },
  { id: 'paytm', name: 'Paytm Money', authType: 'oauth' },
  { id: 'pocketful', name: 'Pocketful', authType: 'oauth' },
  { id: 'rmoney', name: 'RMoney', authType: 'oauth' },
  { id: 'samco', name: 'Samco', authType: 'totp' },
  { id: 'shoonya', name: 'Shoonya', authType: 'totp' },
  { id: 'tradejini', name: 'Tradejini', authType: 'totp' },
  { id: 'tradesmart', name: 'TradeSmart', authType: 'oauth' },
  { id: 'upstox', name: 'Upstox', authType: 'oauth' },
  { id: 'wisdom', name: 'Wisdom Capital', authType: 'totp' },
  { id: 'zebu', name: 'Zebu', authType: 'totp' },
  { id: 'zerodha', name: 'Zerodha', authType: 'oauth' },
] as const

interface BrokerConfig {
  broker_name: string
  broker_api_key: string
  redirect_url: string
}

// Helper function to get Flattrade API key
function getFlattradeApiKey(fullKey: string): string {
  if (!fullKey) return ''
  const parts = fullKey.split(':::')
  return parts.length > 1 ? parts[1] : fullKey
}

// Generate random state for OAuth
function generateRandomState(): string {
  const length = 16
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
  let result = ''
  for (let i = 0; i < length; i++) {
    result += chars.charAt(Math.floor(Math.random() * chars.length))
  }
  return result
}

export default function BrokerSelect() {
  const { user } = useAuthStore()
  const [selectedBroker, setSelectedBroker] = useState<string>('')
  const [isLoading, setIsLoading] = useState(true)
  const [isSubmitting, setIsSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [brokerConfig, setBrokerConfig] = useState<BrokerConfig | null>(null)
  const [apiKey, setApiKey] = useState('')
  const [apiSecret, setApiSecret] = useState('')
  const [savingCreds, setSavingCreds] = useState(false)
  const [editingCreds, setEditingCreds] = useState(false)

  useEffect(() => {
    // Fetch broker configuration
    const fetchBrokerConfig = async () => {
      try {
        const response = await fetch('/auth/broker-config', {
          credentials: 'include',
        })
        const data = await response.json()

        if (data.status === 'success') {
          setBrokerConfig(data)
          // This deployment is Flattrade-only. The bootstrap leaves a neutral
          // placeholder REDIRECT_URL (/zerodha/callback) so the app can boot
          // with no API key; when that placeholder is active, default the
          // selector to Flattrade so the credential form is visible at once.
          if (data.broker_name === 'zerodha') {
            setSelectedBroker('flattrade')
          } else {
            // Auto-select the configured broker
            setSelectedBroker(data.broker_name)
          }
        } else {
          setError(data.message || 'Failed to load broker configuration')
        }
      } catch {
        setError('Failed to load broker configuration')
      } finally {
        setIsLoading(false)
      }
    }

    fetchBrokerConfig()
  }, [])

  const hasSavedKey = Boolean(brokerConfig?.broker_api_key)

  const getFlattradeRedirectUrl = (): string => {
    // Preserve the existing public origin from brokerConfig.redirect_url (the
    // EIP-based callback already registered with Flattrade); only fall back to
    // the browser origin when no config exists yet. A malformed/relative
    // REDIRECT_URL must not crash the render or save handler.
    let origin = window.location.origin
    const existing = brokerConfig?.redirect_url
    if (existing) {
      try {
        origin = new URL(existing.trim()).origin
      } catch {
        // Keep window.location.origin fallback if existing value is relative or invalid
      }
    }
    return `${origin}/flattrade/callback`
  }

  const handleSaveCredentials = async () => {
    const trimmedKey = apiKey.trim()
    const trimmedSecret = apiSecret.trim()
    const parts = trimmedKey.split(':::')
    if (parts.length !== 2 || !parts[0].trim() || !parts[1].trim()) {
      setError('API Key must be in the format client_id:::api_key')
      return
    }
    if (!trimmedSecret) {
      setError('Enter your Flattrade API Secret.')
      return
    }

    setSavingCreds(true)
    setError(null)
    try {
      const csrfRes = await fetch('/auth/csrf-token', { credentials: 'include' })
      const csrfData = await csrfRes.json()
      const res = await fetch('/api/broker/credentials', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          ...(csrfData?.csrf_token ? { 'X-CSRFToken': csrfData.csrf_token } : {}),
        },
        credentials: 'include',
        body: JSON.stringify({
          broker_api_key: trimmedKey,
          broker_api_secret: trimmedSecret,
          redirect_url: getFlattradeRedirectUrl(),
        }),
      })
      const data = await res.json()
      if (!res.ok) {
        throw new Error(data.message || data.error || 'Failed to save credentials')
      }

      let updatedConfig: BrokerConfig | null = null
      for (let i = 0; i < 15; i++) {
        await new Promise((r) => setTimeout(r, 1000))
        try {
          const cfgRes = await fetch('/auth/broker-config', { credentials: 'include' })
          if (cfgRes.ok) {
            const cfg = await cfgRes.json()
            if (
              cfg.status === 'success' &&
              getFlattradeApiKey(cfg.broker_api_key) ===
                getFlattradeApiKey(trimmedKey) &&
              cfg.broker_name === 'flattrade'
            ) {
              updatedConfig = cfg
              break
            }
          }
        } catch {
          // backend restarting; keep polling
        }
      }

      if (!updatedConfig) {
        throw new Error(
          'Credentials saved, but server restart timed out. Refresh and try again.'
        )
      }

      setBrokerConfig(updatedConfig)
      setApiKey('')
      setApiSecret('')
      setEditingCreds(false)
    } catch (error: unknown) {
      setError(error instanceof Error ? error.message : 'Error saving broker credentials')
    } finally {
      setSavingCreds(false)
    }
  }

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault()

    if (!selectedBroker) {
      setError('Please select a broker')
      return
    }

    if (!brokerConfig) {
      setError('Broker configuration not loaded')
      return
    }

    setIsSubmitting(true)
    let loginUrl = ''

    const { broker_api_key, redirect_url } = brokerConfig
    // Build login URL based on broker type (matching original broker.html logic)
    switch (selectedBroker) {
      case 'fivepaisa':
      case 'fivepaisaxts':
      case 'aliceblue':
      case 'angel':
      case 'mstock':
      case 'indmoney':
      case 'deltaexchange':
      case 'jainamxts':
      case 'dhan_sandbox':
      case 'definedge':
      case 'firstock':
      case 'samco':
      case 'motilal':
      case 'nubra':
      case 'groww':
      case 'ibulls':
      case 'iifl':
      case 'kotak':
      case 'rmoney':
      case 'shoonya':
      case 'tradejini':
      case 'tradesmart':
      case 'wisdom':
      case 'zebu':
        // Brokers using callback route (form-based or redirect-based)
        loginUrl = `/${selectedBroker}/callback`
        break

      case 'iiflcapital':
        // Route via backend callback endpoint to centralize URL generation and
        // avoid provider-specific redirect parameter parsing differences.
        loginUrl = '/iiflcapital/callback'
        break

      case 'dhan':
        loginUrl = '/dhan/initiate-oauth'
        break

      case 'compositedge':
        loginUrl = `https://xts.compositedge.com/interactive/thirdparty?appKey=${broker_api_key}&returnURL=${redirect_url}`
        break

      case 'flattrade': {
        const flattradeApiKey = getFlattradeApiKey(broker_api_key)
        if (!flattradeApiKey || !broker_api_key) {
          setError('Save your Flattrade API Key and Secret before connecting.')
          setEditingCreds(true)
          setIsSubmitting(false)
          return
        }
        loginUrl = `https://auth.flattrade.in/?app_key=${encodeURIComponent(flattradeApiKey)}`
        break
      }

      case 'fyers':
        loginUrl = `https://api-t1.fyers.in/api/v3/generate-authcode?client_id=${broker_api_key}&redirect_uri=${redirect_url}&response_type=code&state=2e9b44629ebb28226224d09db3ffb47c`
        break

      case 'upstox':
        loginUrl = `https://api.upstox.com/v2/login/authorization/dialog?response_type=code&client_id=${broker_api_key}&redirect_uri=${redirect_url}`
        break

      case 'zerodha':
        loginUrl = `https://kite.trade/connect/login?api_key=${broker_api_key}`
        break

      case 'arrow':
        // Arrow hosted login; redirects back to /arrow/callback with request-token.
        loginUrl = `https://app.arrow.trade/app/login?appID=${broker_api_key}`
        break

      case 'hdfcsecurities':
        // HDFC Securities InvestRight hosted login (credentials + 2FA +
        // consent); redirects back to the app's registered callback with a
        // request token.
        loginUrl = `https://developer.hdfcsec.com/oapi/v1/login?api_key=${broker_api_key}`
        break

      case 'hdfcsky':
        // HDFC Sky hosted login (credentials + 2FA + consent); redirects back
        // to the app's registered callback with a request token.
        loginUrl = `https://developer.hdfcsky.com/oapi/v1/login?api_key=${broker_api_key}`
        break

      case 'paytm':
        loginUrl = `https://login.paytmmoney.com/merchant-login?apiKey=${broker_api_key}&state={default}`
        break

      case 'pocketful': {
        const state = generateRandomState()
        localStorage.setItem('pocketful_oauth_state', state)
        const scope = 'orders holdings'
        loginUrl = `https://trade.pocketful.in/oauth2/auth?client_id=${broker_api_key}&redirect_uri=${redirect_url}&response_type=code&scope=${encodeURIComponent(scope)}&state=${encodeURIComponent(state)}`
        break
      }

      default:
        setError('Please select a broker')
        setIsSubmitting(false)
        return
    }

    // Use setTimeout to ensure state updates complete before navigation
    setTimeout(() => {
      window.location.href = loginUrl
    }, 100)
  }

  if (isLoading) {
    return (
      <div className="min-h-screen flex items-center justify-center">
        <Loader2 className="h-8 w-8 animate-spin" />
      </div>
    )
  }

  return (
    <div className="min-h-screen flex items-center justify-center py-8 px-4">
      <div className="container max-w-6xl">
        <div className="flex flex-col lg:flex-row items-center justify-between gap-8 lg:gap-16">
          {/* Right side broker form - Shown first on mobile */}
          <Card className="w-full max-w-md shadow-xl order-1 lg:order-2">
            <CardHeader className="text-center">
              <div className="flex justify-center mb-4">
                <img src="/logo.png" alt="OpenAlgo" className="h-20 w-20" />
              </div>
              <CardTitle className="text-2xl">Connect Your Trading Account</CardTitle>
              <CardDescription>
                Welcome, <span className="font-medium">{user?.username}</span>!
              </CardDescription>
            </CardHeader>
            <CardContent>
              {error && (
                <Alert variant="destructive" className="mb-4">
                  <AlertDescription>{error}</AlertDescription>
                </Alert>
              )}

              <form onSubmit={handleSubmit} className="space-y-6">
                <div className="space-y-2">
                  <Label htmlFor="broker-select" className="block text-center">
                    Login with your Broker
                  </Label>
                  <Select
                    value={selectedBroker}
                    onValueChange={setSelectedBroker}
                    disabled={isSubmitting}
                  >
                    <SelectTrigger id="broker-select" className="w-full">
                      <SelectValue placeholder="Select a Broker" />
                    </SelectTrigger>
                    <SelectContent>
                      {allBrokers
                        .filter(
                          (broker) =>
                            broker.id === brokerConfig?.broker_name ||
                            broker.id === 'flattrade'
                        )
                        .map((broker) => (
                          <SelectItem key={broker.id} value={broker.id}>
                            {broker.name}
                          </SelectItem>
                        ))}
                    </SelectContent>
                  </Select>
                </div>

                {selectedBroker === 'flattrade' && (
                  <div className="space-y-4">
                    {brokerConfig?.redirect_url && (
                      <Alert>
                        <AlertDescription className="text-xs">
                          Set this Redirect URL in{' '}
                          <a
                            href="https://wall.flattrade.in"
                            target="_blank"
                            rel="noreferrer"
                            className="underline font-medium"
                          >
                            wall.flattrade.in
                          </a>
                          :{' '}
                          <code className="select-all font-mono">
                            {getFlattradeRedirectUrl()}
                          </code>
                        </AlertDescription>
                      </Alert>
                    )}

                    {!hasSavedKey || editingCreds ? (
                      <div className="space-y-3 rounded-md border p-4">
                        <div className="space-y-1">
                          <Label htmlFor="flattrade-api-key">Flattrade API Key</Label>
                          <Input
                            id="flattrade-api-key"
                            type="text"
                            placeholder="client_id:::api_key"
                            value={apiKey}
                            onChange={(e) => setApiKey(e.target.value)}
                            disabled={savingCreds}
                          />
                        </div>
                        <div className="space-y-1">
                          <Label htmlFor="flattrade-api-secret">
                            Flattrade API Secret
                          </Label>
                          <Input
                            id="flattrade-api-secret"
                            type="password"
                            placeholder="Enter API Secret"
                            value={apiSecret}
                            onChange={(e) => setApiSecret(e.target.value)}
                            disabled={savingCreds}
                          />
                        </div>
                        <div className="flex gap-2">
                          <Button
                            type="button"
                            onClick={handleSaveCredentials}
                            disabled={
                              savingCreds || !apiKey.trim() || !apiSecret.trim()
                            }
                            className="w-full"
                          >
                            {savingCreds ? 'Saving & Restarting...' : 'Save Credentials'}
                          </Button>
                          {hasSavedKey && (
                            <Button
                              type="button"
                              variant="outline"
                              onClick={() => setEditingCreds(false)}
                              disabled={savingCreds}
                            >
                              Cancel
                            </Button>
                          )}
                        </div>
                      </div>
                    ) : (
                      <div className="flex items-center justify-between rounded-md border px-3 py-2 text-sm">
                        <span>
                          API Key configured:{' '}
                          <code className="font-mono">
                            {getFlattradeApiKey(brokerConfig?.broker_api_key ?? '').slice(0, 6)}...
                          </code>
                        </span>
                        <Button
                          type="button"
                          variant="ghost"
                          size="sm"
                          onClick={() => {
                            setApiKey(brokerConfig?.broker_api_key ?? '')
                            setEditingCreds(true)
                          }}
                        >
                          Edit
                        </Button>
                      </div>
                    )}
                  </div>
                )}

                {(selectedBroker === 'zerodha' || selectedBroker === 'dhan') && (
                  <Alert className="border-amber-500/50 bg-amber-500/10">
                    <Info className="h-4 w-4 text-amber-500" />
                    <AlertDescription className="text-amber-700 dark:text-amber-400">
                      {selectedBroker === 'zerodha'
                        ? 'Zerodha requires an active Kite Connect data subscription for market data access.'
                        : 'Dhan requires an active Data API subscription for market data access.'}
                    </AlertDescription>
                  </Alert>
                )}

                <Button
                  type="submit"
                  className="w-full"
                  disabled={
                    !selectedBroker ||
                    isSubmitting ||
                    savingCreds ||
                    (selectedBroker === 'flattrade' && (!hasSavedKey || editingCreds))
                  }
                >
                  {isSubmitting ? (
                    <>
                      <Loader2 className="mr-2 h-4 w-4 animate-spin" />
                      Connecting...
                    </>
                  ) : (
                    <>
                      <ExternalLink className="mr-2 h-4 w-4" />
                      Connect Account
                    </>
                  )}
                </Button>
              </form>

              <div className="mt-6 text-center text-sm">
                <BrokerAuthSignOut />
              </div>
            </CardContent>
          </Card>

          {/* Left side content - Shown second on mobile */}
          <div className="flex-1 max-w-xl text-center lg:text-left order-2 lg:order-1">
            <h1 className="text-4xl lg:text-5xl font-bold mb-6">
              Connect Your <span className="text-primary">Broker</span>
            </h1>
            <p className="text-lg lg:text-xl mb-8 text-muted-foreground">
              Link your trading account to start executing trades through OpenAlgo's algorithmic
              trading platform.
            </p>

            <Alert className="mb-6">
              <BookOpen className="h-4 w-4" />
              <AlertTitle>Need Help?</AlertTitle>
              <AlertDescription>Check our documentation for broker setup guides.</AlertDescription>
            </Alert>

            <div className="flex justify-center lg:justify-start gap-4">
              <Button variant="outline" asChild>
                <a href="https://docs.openalgo.in" target="_blank" rel="noopener noreferrer">
                  <BookOpen className="mr-2 h-4 w-4" />
                  Documentation
                </a>
              </Button>
            </div>
          </div>
        </div>
      </div>
    </div>
  )
}
