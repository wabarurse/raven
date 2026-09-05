import { Tabs } from 'expo-router'

export default function TabsLayout() {
  return (
    <Tabs
      screenOptions={{
        tabBarStyle: {
          backgroundColor: '#0a0a0a',
          borderTopColor: '#262626',
        },
        tabBarActiveTintColor: '#e5e5e5',
        tabBarInactiveTintColor: '#525252',
        headerStyle: { backgroundColor: '#0a0a0a' },
        headerTintColor: '#e5e5e5',
      }}
    >
      <Tabs.Screen
        name="notes"
        options={{
          title: 'Notes',
          tabBarLabel: 'Notes',
          headerShown: false,
        }}
      />
      <Tabs.Screen
        name="hnotes"
        options={{
          title: 'Handwritten',
          tabBarLabel: 'Handwritten',
          headerShown: false,
        }}
      />
      <Tabs.Screen
        name="todos"
        options={{
          title: 'Todos',
          tabBarLabel: 'Todos',
          headerShown: false,
        }}
      />
      <Tabs.Screen
        name="events"
        options={{
          title: 'Events',
          tabBarLabel: 'Events',
          headerShown: false,
        }}
      />
      <Tabs.Screen
        name="habits"
        options={{
          title: 'Habits',
          tabBarLabel: 'Habits',
          headerShown: false,
        }}
      />
      <Tabs.Screen
        name="graph"
        options={{
          title: 'Graph',
          tabBarLabel: 'Graph',
          headerShown: false,
        }}
      />
    </Tabs>
  )
}
