export async function loadTextFile(): Promise<string> {
  const { text } = await loadTextFileWithName();
  return text;
}

export class FileSelectionCancelledError extends Error {}

export function selectFile(): Promise<File> {
  return new Promise((resolve, reject) => {
    const input = document.createElement('input');
    input.type = 'file';
    input.accept = 'application/json,.json';
    input.addEventListener('cancel', () => reject(new FileSelectionCancelledError()), { once: true });

    input.onchange = () => {
      const file = input.files?.[0];
      if (!file) {
        reject(new FileSelectionCancelledError());
        return;
      }

      resolve(file);
    };

    input.click();
  });
}

export async function loadTextFileWithName(): Promise<{ name: string; text: string }> {
  const file = await selectFile();
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve({ name: file.name, text: reader.result as string });
    reader.onerror = () => reject(reader.error);
    reader.readAsText(file);
  });
}
