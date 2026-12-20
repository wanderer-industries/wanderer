import { readMapVisits, recordMapVisit } from './mapVisits';

const USER_ID = 'test-user';
const STORAGE_KEY = `wanderer:maps:visits:${USER_ID}`;

beforeEach(() => {
  localStorage.clear();
});

afterEach(() => jest.restoreAllMocks());

it('starts with no visit history', () => {
  expect(readMapVisits(USER_ID)).toEqual({});
  expect(readMapVisits()).toEqual({});
});

it('stores successful visits separately for each user', () => {
  recordMapVisit(USER_ID, 'alpha');
  recordMapVisit('another-user', 'beta');
  expect(Object.keys(readMapVisits(USER_ID))).toEqual(['alpha']);
  expect(Object.keys(readMapVisits('another-user'))).toEqual(['beta']);
});

it('updates a revisited map to be the most recent even with equal or backwards clock values', () => {
  jest.spyOn(Date, 'now').mockReturnValue(1000);
  recordMapVisit(USER_ID, 'alpha');
  recordMapVisit(USER_ID, 'beta');
  jest.mocked(Date.now).mockReturnValue(900);
  recordMapVisit(USER_ID, 'alpha');
  expect(readMapVisits(USER_ID)).toEqual({ alpha: 1002, beta: 1001 });
});

it.each(['not json', 'null', '[]', '"text"', '42'])('ignores malformed stored history: %s', value => {
  localStorage.setItem(STORAGE_KEY, value);
  expect(readMapVisits(USER_ID)).toEqual({});
});

it('accepts only positive integer visit timestamps', () => {
  localStorage.setItem(
    STORAGE_KEY,
    JSON.stringify({ alpha: 1000, beta: '2000', gamma: -1, delta: 1.5, epsilon: null }),
  );
  expect(readMapVisits(USER_ID)).toEqual({ alpha: 1000 });
});

it('keeps the map usable when browser storage is blocked', () => {
  jest.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
    throw new Error('Storage blocked');
  });
  jest.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
    throw new Error('Storage blocked');
  });
  expect(readMapVisits(USER_ID)).toEqual({});
  expect(() => recordMapVisit(USER_ID, 'alpha')).not.toThrow();
});
