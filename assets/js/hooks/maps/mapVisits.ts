const STORAGE_KEY_PREFIX = 'wanderer:maps:visits:';

export const readMapVisits = (userId?: string): Record<string, number> => {
  if (!userId) return {};

  try {
    const value: unknown = JSON.parse(localStorage.getItem(`${STORAGE_KEY_PREFIX}${userId}`) ?? '{}');
    if (!value || typeof value !== 'object' || Array.isArray(value)) return {};

    return Object.fromEntries(
      Object.entries(value).filter(
        ([slug, timestamp]) => slug.length > 0 && Number.isSafeInteger(timestamp) && timestamp > 0,
      ),
    );
  } catch {
    return {};
  }
};

export const recordMapVisit = (userId: string | undefined, mapSlug: string) => {
  if (!userId || !mapSlug) return;

  try {
    const visits = readMapVisits(userId);
    // Keep visit order even when the clock moves backwards or two opens share a millisecond.
    visits[mapSlug] = Object.values(visits).reduce((latest, timestamp) => Math.max(latest, timestamp + 1), Date.now());
    localStorage.setItem(`${STORAGE_KEY_PREFIX}${userId}`, JSON.stringify(visits));
  } catch {
    // Storage can be unavailable in restricted browser contexts.
  }
};
