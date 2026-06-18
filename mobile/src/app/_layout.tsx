import { QueryClientProvider } from '@tanstack/react-query'
import { Stack } from 'expo-router'
import { StatusBar } from 'expo-status-bar'
import { useColorScheme } from 'react-native'
import { SafeAreaProvider } from 'react-native-safe-area-context'
import Toast from 'react-native-toast-message'
import { PortalProvider } from '@tamagui/portal'
import { TamaguiProvider } from 'tamagui'
import { tamaguiConfig } from '../../tamagui.config'
import { queryClient } from '@/lib/queryClient'

// Global uncaught error handler — logs fatals without crashing silently
if (typeof ErrorUtils !== 'undefined') {
  ErrorUtils.setGlobalHandler((error: unknown, isFatal?: boolean) => {
    console.error('Uncaught JS exception', { error, isFatal })
  })
}

export default function RootLayout() {
  const colorScheme = useColorScheme()

  return (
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
            </Stack>
            <Toast />
            <StatusBar style="light" />
          </SafeAreaProvider>
        </QueryClientProvider>
      </PortalProvider>
    </TamaguiProvider>
  )
}
