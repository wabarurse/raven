import { BrowserWindow, dialog, shell } from 'electron'
import { writeFile } from 'fs/promises'

export type ExportPdfResult = {
  ok: boolean
  canceled?: boolean
  path?: string
  error?: string
}

// Renders a self-contained HTML document to a PDF the user chooses a location for.
// A hidden BrowserWindow is used purely as a headless renderer: it loads the HTML,
// prints it to a PDF buffer, and is torn down. The renderer never touches the disk.
export async function exportHtmlToPdf(
  html: string,
  defaultFileName: string
): Promise<ExportPdfResult> {
  const win = new BrowserWindow({
    show: false,
    webPreferences: { sandbox: true, javascript: false },
  })

  try {
    await win.loadURL(`data:text/html;charset=utf-8,${encodeURIComponent(html)}`)

    const pdf = await win.webContents.printToPDF({
      printBackground: true,
      pageSize: 'A4',
    })

    const { canceled, filePath } = await dialog.showSaveDialog({
      title: 'Export Note as PDF',
      defaultPath: defaultFileName,
      filters: [{ name: 'PDF', extensions: ['pdf'] }],
    })

    if (canceled || !filePath) {
      return { ok: false, canceled: true }
    }

    await writeFile(filePath, pdf)
    shell.showItemInFolder(filePath)
    return { ok: true, path: filePath }
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) }
  } finally {
    win.destroy()
  }
}
