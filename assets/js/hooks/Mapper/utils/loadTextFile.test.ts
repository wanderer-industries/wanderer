import { FileSelectionCancelledError, loadTextFile, loadTextFileWithName, selectFile } from './loadTextFile';

const FILE_NAME = 'Тестовый экспорт – 1200.json';
const FILE_TEXT = '{"version":2,"systems":[]}';

afterEach(() => jest.restoreAllMocks());

test('returns the selected filename and preserves the text-only API', async () => {
  const file = new File([FILE_TEXT], FILE_NAME, { type: 'application/json' });
  jest.spyOn(HTMLInputElement.prototype, 'click').mockImplementation(function (this: HTMLInputElement) {
    Object.defineProperty(this, 'files', { value: [file] });
    this.dispatchEvent(new Event('change'));
  });

  await expect(loadTextFileWithName()).resolves.toEqual({ name: FILE_NAME, text: FILE_TEXT });
  await expect(loadTextFile()).resolves.toBe(FILE_TEXT);
});

test('settles cancellation and allows selecting a file on the next attempt', async () => {
  const file = new File([FILE_TEXT], FILE_NAME, { type: 'application/json' });
  jest
    .spyOn(HTMLInputElement.prototype, 'click')
    .mockImplementationOnce(function (this: HTMLInputElement) {
      this.dispatchEvent(new Event('cancel'));
    })
    .mockImplementationOnce(function (this: HTMLInputElement) {
      Object.defineProperty(this, 'files', { value: [file] });
      this.dispatchEvent(new Event('change'));
    });

  await expect(selectFile()).rejects.toBeInstanceOf(FileSelectionCancelledError);
  await expect(selectFile()).resolves.toBe(file);
});
