import { QueryClientProvider } from '@tanstack/react-query'
import { Stack } from 'expo-router'
import { StatusBar } from 'expo-status-bar'
import { useEffect } from 'react'
import { useColorScheme } from 'react-native'
import { SafeAreaProvider } from 'react-native-safe-area-context'
import Toast from 'react-native-toast-message'
import { PortalProvider } from '@tamagui/portal'
import { TamaguiProvider } from 'tamagui'
import { tamaguiConfig } from '../../tamagui.config'
import { queryClient } from '@/lib/queryClient'
import { NotesEngineProvider } from '@notes-engine'
import { HnoteEngineProvider } from '@hnote-engine'
import { installSyncScheduler } from '@hnote-engine/sync/scheduler'

// Global uncaught error handler — logs fatals without crashing silently
if (typeof ErrorUtils !== 'undefined') {
  ErrorUtils.setGlobalHandler((error: unknown, isFatal?: boolean) => {
    console.error('Uncaught JS exception', { error, isFatal })
  })
}

export default function RootLayout() {
  const colorScheme = useColorScheme()

  const apiUrl = process.env.EXPO_PUBLIC_API_URL ?? 'https://twozero-api.wq0x2e82a.com'

  // Local-first hnotes: hydrate on first launch, then push on foreground
  // (daily) / background / manual "Sync now" — never per-edit.
  useEffect(
    () =>
      installSyncScheduler(apiUrl, {
        onHydrated: () => queryClient.invalidateQueries({ queryKey: ['hnotes'] }),
      }),
    [apiUrl],
  )

  return (
    <NotesEngineProvider baseUrl={apiUrl}>
    <HnoteEngineProvider baseUrl={apiUrl}>
    <TamaguiProvider config={tamaguiConfig} defaultTheme={colorScheme === 'dark' ? 'dark' : 'light'}>
      <PortalProvider>
        <QueryClientProvider client={queryClient}>
          <SafeAreaProvider>
            <Stack
              screenOptions={{
                headerStyle: { backgroundColor: '#0a0a0a' },
                headerTintColor: '#e5e5e5',
                contentStyle: { backgroundColor: '#0a0a0a' },
              }}
            >
              <Stack.Screen name="(tabs)" options={{ headerShown: false }} />
              <Stack.Screen
                name="notes/[id]"
                options={{ title: 'Note', headerBackTitle: 'Notes' }}
              />
              <Stack.Screen
                name="hnotes/[id]"
                options={{ title: 'Drawing', headerBackTitle: 'Handwritten' }}
              />
              <Stack.Screen
                name="todos/[id]"
                options={{ title: 'Todo', headerBackTitle: 'Todos' }}
              />
              <Stack.Screen
                name="events/[id]"
                options={{ title: 'Event', headerBackTitle: 'Events' }}
              />
              <Stack.Screen
                name="habits/[id]"
                options={{ title: 'Habit', headerBackTitle: 'Habits' }}
              />
              <Stack.Screen
                name="files/[id]"
                options={{ title: 'File', headerBackTitle: 'Files' }}
              />
            </Stack>
            <Toast />
            <StatusBar style="light" />
          </SafeAreaProvider>
        </QueryClientProvider>
      </PortalProvider>
    </TamaguiProvider>
    </HnoteEngineProvider>
    </NotesEngineProvider>
  )
}
