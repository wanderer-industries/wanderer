import { FileSelectionCancelledError, selectFile } from '../Mapper/utils/loadTextFile';
import { saveTextFile } from '../Mapper/utils/saveToFile';

interface MapContentsTransferHook {
  el: HTMLElement;
  handleEvent: (event: string, callback: (payload: { id: string; filename: string; content: string }) => void) => void;
  pushEventTo: (target: HTMLElement, event: string, payload: Record<string, unknown>) => void;
  importClick?: () => Promise<void>;
  uploading?: boolean;
}

export default {
  mounted(this: MapContentsTransferHook) {
    this.handleEvent('download-map-contents', ({ id, filename, content }) => {
      if (id === this.el.id) {
        saveTextFile(filename, content);
      }
    });

    this.importClick = async () => {
      if (this.uploading) return;
      this.uploading = true;
      try {
        const file = await selectFile();
        if (file.size > Number(this.el.dataset.maxFileBytes)) {
          this.pushEventTo(this.el, 'import-file-error', { code: 'too_large' });
          return;
        }

        const response = await fetch(this.el.dataset.uploadUrl!, {
          method: 'POST',
          credentials: 'same-origin',
          headers: {
            'content-type': 'application/octet-stream',
            'x-csrf-token': document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content ?? '',
            'x-import-target': this.el.dataset.uploadToken!,
            'x-file-name': encodeURIComponent(file.name),
          },
          body: file,
        });

        if (!response.ok || response.redirected) {
          this.pushEventTo(this.el, 'import-file-error', {
            code: response.status === 413 ? 'too_large' : 'invalid_file',
          });
        }
      } catch (error) {
        if (error instanceof FileSelectionCancelledError) return;
        this.pushEventTo(this.el, 'import-file-error', {});
      } finally {
        this.uploading = false;
      }
    };

    this.el.querySelector('[data-import-map]')?.addEventListener('click', this.importClick);
  },

  destroyed(this: MapContentsTransferHook) {
    if (this.importClick) {
      this.el.querySelector('[data-import-map]')?.removeEventListener('click', this.importClick);
    }
  },
};
