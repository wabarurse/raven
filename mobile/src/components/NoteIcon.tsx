import { Text } from 'react-native'
export type NoteIconName = 'back' | 'forward' | 'search' | 'new' | 'tabs' | 'more' | 'read' | 'edit' | 'sidebar' | 'outline' | 'files' | 'folder' | 'sort' | 'bookmark' | 'graph' | 'recenter' | 'settings' | 'trash'
export type NoteIconProps = { name: NoteIconName; color?: string; size?: number }
const symbols: Record<NoteIconName, string> = { back: '‹', forward: '›', search: '⌕', new: '+', tabs: '▢', more: '⋯', read: '▱', edit: '✎', sidebar: '☰', outline: '≡', files: '▤', folder: '▱', sort: '↕', bookmark: '♧', graph: '⋈', recenter: '⌖', settings: '☷', trash: '⌫' }
export function NoteIcon({ name, color = '#b3b3b3', size = 21 }: NoteIconProps) { return <Text accessible={false} style={{ color, fontSize: size, lineHeight: size + 4 }}>{symbols[name]}</Text> }
