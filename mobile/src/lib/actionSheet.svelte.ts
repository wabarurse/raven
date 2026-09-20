// A bottom action sheet (the Expo app's Alert/ActionSheetIOS menus), shown by
// ActionSheet.svelte at the app root. `choose` resolves with the picked
// option's index, or -1 when dismissed.

export type SheetOption = { text: string; destructive?: boolean; disabled?: boolean }
type Request = { title?: string; message?: string; options: SheetOption[]; resolve: (index: number) => void }

class ActionSheets {
  current = $state<Request | null>(null)

  choose = (title: string | undefined, options: SheetOption[], message?: string): Promise<number> =>
    new Promise((resolve) => {
      this.current?.resolve(-1)
      this.current = { title, message, options, resolve }
    })

  close = (index: number): void => {
    const request = this.current
    this.current = null
    request?.resolve(index)
  }
}

export const actionSheet = new ActionSheets()

/** A destructive confirmation (the Expo app's two-button Alert). */
export async function confirmDestructive(title: string, message: string, action: string): Promise<boolean> {
  return (await actionSheet.choose(title, [{ text: action, destructive: true }], message)) === 0
}
