import { loadTextFileWithName } from '../Mapper/utils/loadTextFile';
import { saveTextFile } from '../Mapper/utils/saveToFile';

interface MapContentsTransferHook {
  el: HTMLElement;
  handleEvent: (event: string, callback: (payload: { id: string; filename: string; content: string }) => void) => void;
  pushEventTo: (target: HTMLElement, event: string, payload: Record<string, unknown>) => void;
  importClick?: () => Promise<void>;
}

export default {
  mounted(this: MapContentsTransferHook) {
    this.handleEvent('download-map-contents', ({ id, filename, content }) => {
      if (id === this.el.id) {
        saveTextFile(filename, content);
      }
    });

    this.importClick = async () => {
      try {
        const { name, text } = await loadTextFileWithName();
        const data: unknown = JSON.parse(text);
        this.pushEventTo(this.el, 'preview-import', { data, filename: name });
      } catch {
        this.pushEventTo(this.el, 'import-file-error', {});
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
