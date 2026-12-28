import MapContentsTransfer from './mapContentsTransfer';
import { FileSelectionCancelledError, selectFile } from '../Mapper/utils/loadTextFile';

jest.mock('../Mapper/utils/loadTextFile', () => ({
  ...jest.requireActual('../Mapper/utils/loadTextFile'),
  selectFile: jest.fn(),
}));

const FILE = new File(['{"version":2,"systems":[]}'], 'map.json', { type: 'application/json' });
const originalFetch = global.fetch;

beforeEach(() => {
  jest.clearAllMocks();
  document.head.innerHTML = '<meta name="csrf-token" content="csrf-value">';
  global.fetch = jest.fn().mockResolvedValue({ ok: true, status: 200, redirected: false });
  (selectFile as jest.Mock).mockResolvedValue(FILE);
});

afterEach(() => jest.restoreAllMocks());
afterAll(() => {
  global.fetch = originalFetch;
});

function mountHook() {
  const el = document.createElement('section');
  el.dataset.uploadUrl = '/maps/test/import-file';
  el.dataset.uploadToken = 'signed-target';
  el.dataset.maxFileBytes = '100';
  const context = {
    el,
    handleEvent: jest.fn(),
    pushEventTo: jest.fn(),
    importClick: undefined as (() => Promise<void>) | undefined,
  };
  MapContentsTransfer.mounted.call(context);
  return context;
}

test('posts the raw file over HTTP without reading it or sending its contents through LiveView', async () => {
  const read = jest.spyOn(FileReader.prototype, 'readAsText');
  const hook = mountHook();
  await hook.importClick!();

  expect(fetch).toHaveBeenCalledWith('/maps/test/import-file', {
    method: 'POST',
    credentials: 'same-origin',
    body: FILE,
    headers: {
      'content-type': 'application/octet-stream',
      'x-csrf-token': 'csrf-value',
      'x-import-target': 'signed-target',
      'x-file-name': 'map.json',
    },
  });
  expect(read).not.toHaveBeenCalled();
  expect(hook.pushEventTo).not.toHaveBeenCalled();
});

test('rejects an oversized selected file before starting the HTTP request', async () => {
  const hook = mountHook();
  hook.el.dataset.maxFileBytes = String(FILE.size - 1);
  await hook.importClick!();
  expect(fetch).not.toHaveBeenCalled();
  expect(hook.pushEventTo).toHaveBeenCalledWith(hook.el, 'import-file-error', { code: 'too_large' });
});

test('handles the server size rejection independently of the browser check', async () => {
  (fetch as jest.Mock).mockResolvedValue({ ok: false, status: 413 });
  const hook = mountHook();
  await hook.importClick!();
  expect(hook.pushEventTo).toHaveBeenCalledWith(hook.el, 'import-file-error', { code: 'too_large' });
});

test('cancellation preserves the preview and unlocks the next import attempt', async () => {
  (selectFile as jest.Mock).mockRejectedValueOnce(new FileSelectionCancelledError());
  const hook = mountHook();
  await hook.importClick!();
  expect(fetch).not.toHaveBeenCalled();
  expect(hook.pushEventTo).not.toHaveBeenCalled();

  await hook.importClick!();
  expect(fetch).toHaveBeenCalledTimes(1);
});
