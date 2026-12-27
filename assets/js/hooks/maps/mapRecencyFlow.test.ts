import MapperHook from '../Mapper';
import MapViewPreference from './mapViewPreference';
import { readMapVisits } from './mapVisits';

jest.mock('../Mapper/MapRoot', () => ({ __esModule: true, default: () => null }));

const USER_ID = 'recency-flow-user';

beforeEach(() => localStorage.clear());
afterEach(() => jest.restoreAllMocks());

const openMap = (slug: string) => {
  const el = document.createElement('div');
  el.dataset.userId = USER_ID;
  const handlers = new Map<string, (payload: unknown) => void>();
  const hook = {
    ...MapperHook,
    el,
    handleEvent: jest.fn((event: string, handler: (payload: unknown) => void) => handlers.set(event, handler)),
  };
  const handler = jest.fn();
  hook.handleEventWrapper('map_event', handler);
  const receive = handlers.get('map_event')!;
  receive({ type: 'init', body: { map_slug: slug } });
  expect(handler).toHaveBeenCalledWith({ type: 'init', body: { map_slug: slug } });
  return receive;
};

it('passes successful map openings to the list even when no view mode preference exists', () => {
  jest.spyOn(Date, 'now').mockReturnValue(1000);
  openMap('alpha');
  openMap('gamma');
  openMap('beta');

  const el = document.createElement('div');
  el.dataset.userId = USER_ID;
  const pushEvent = jest.fn();
  const hook = { ...MapViewPreference, el, pushEvent };
  hook.mounted();
  expect(pushEvent).toHaveBeenCalledWith('set-map-recency', {
    visits: { alpha: 1000, gamma: 1001, beta: 1002 },
  });
  hook.destroyed();
});

it('does not record unrelated events or repeated initialization in an already open map', () => {
  jest.spyOn(Date, 'now').mockReturnValue(1000);
  const receive = openMap('alpha');
  openMap('beta');
  receive({ type: 'update_systems', body: [] });
  receive({ type: 'init', body: { map_slug: 'alpha' } });
  expect(readMapVisits(USER_ID)).toEqual({ alpha: 1000, beta: 1001 });
});
