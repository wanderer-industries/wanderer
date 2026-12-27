import { act } from 'react';
import { createRoot, Root } from 'react-dom/client';
import { useMapperHandlers } from './useMapperHandlers';

jest.mock('./hooks/usePageVisibility', () => ({ __esModule: true, default: () => true }));

let root: Root;
let container: HTMLDivElement;
let handlers: ReturnType<typeof useMapperHandlers>;
const command = jest.fn();
const pushEventAsync = jest.fn();
const provider = { current: { command } };
const hooks = { current: { pushEventAsync } };
const refs = [provider];

const Harness = () => {
  handlers = useMapperHandlers(refs as any, hooks);
  return <div>{handlers.maintenanceEnabled ? 'maintenance' : 'map'}</div>;
};

beforeEach(() => {
  (globalThis as any).IS_REACT_ACT_ENVIRONMENT = true;
  jest.useFakeTimers();
  jest.clearAllMocks();
  provider.current = { command };
  container = document.createElement('div');
  root = createRoot(container);
  act(() => root.render(<Harness />));
});

afterEach(() => {
  act(() => root.unmount());
  jest.useRealTimers();
});

it('handles a maintenance-only init before dispatching any map data', async () => {
  act(() => handlers.handleMapEvent({ type: 'init', body: { maintenance: { enabled: true } } }));
  expect(container.textContent).toBe('maintenance');
  act(() => jest.advanceTimersByTime(50));
  expect(command).not.toHaveBeenCalled();
  expect(await handlers.handleCommand({ type: 'delete_systems', data: [1] })).toEqual({ error: 'map_maintenance' });
  expect(pushEventAsync).not.toHaveBeenCalled();
});

it('discards queued updates and ignores new updates while the map is paused', () => {
  act(() => {
    handlers.handleMapEvent({ type: 'update_systems', body: ['old'] });
    handlers.handleMapEvent({ type: 'maintenance', body: { enabled: true } });
    handlers.handleMapEvent({ type: 'add_systems', body: ['late'] });
  });
  act(() => jest.advanceTimersByTime(50));
  expect(command).not.toHaveBeenCalled();
  expect(container.textContent).toBe('maintenance');
});

it('keeps the notice until a full init can reach the freshly mounted provider', async () => {
  act(() => handlers.handleMapEvent({ type: 'maintenance', body: { enabled: true } }));
  act(() => handlers.handleMapEvent({ type: 'maintenance', body: { enabled: false } }));
  expect(container.textContent).toBe('maintenance');
  provider.current = null as any;
  const body = { maintenance: { enabled: false }, systems: ['from database'] };
  act(() => handlers.handleMapEvent({ type: 'init', body }));
  act(() => jest.advanceTimersByTime(20));
  expect(command).not.toHaveBeenCalled();
  provider.current = { command };
  act(() => jest.advanceTimersByTime(20));
  expect(container.textContent).toBe('map');
  expect(command).toHaveBeenCalledTimes(1);
  expect(command).toHaveBeenCalledWith('init', body);
  await handlers.handleCommand({ type: 'delete_systems', data: [1] });
  expect(pushEventAsync).toHaveBeenCalledWith('delete_systems', [1]);
});
