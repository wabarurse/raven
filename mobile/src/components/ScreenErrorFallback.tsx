import { StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import type { FallbackProps } from 'react-error-boundary'

export function ScreenErrorFallback({ error, resetErrorBoundary }: FallbackProps) {
  const message =
    typeof error === 'object' && error !== null && 'message' in error
      ? String((error as { message: unknown }).message)
      : 'An unexpected error occurred'

  return (
    <View style={styles.container}>
      <Text style={styles.title}>Something went wrong</Text>
      <Text style={styles.message}>{message}</Text>
      <TouchableOpacity style={styles.button} onPress={resetErrorBoundary}>
        <Text style={styles.buttonText}>Try again</Text>
      </TouchableOpacity>
    </View>
  )
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    padding: 24,
    backgroundColor: '#0a0a0a',
  },
  title: {
    fontSize: 16,
    fontWeight: '600',
    color: '#e5e5e5',
    marginBottom: 8,
  },
  message: {
    fontSize: 13,
    color: '#737373',
    textAlign: 'center',
    marginBottom: 24,
  },
  button: {
    backgroundColor: '#262626',
    paddingHorizontal: 16,
    paddingVertical: 8,
    borderRadius: 8,
  },
  buttonText: {
    fontSize: 13,
    color: '#e5e5e5',
  },
})
