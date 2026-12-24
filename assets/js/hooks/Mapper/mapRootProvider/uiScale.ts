export const DEFAULT_UI_SCALE = 100;
export const MIN_UI_SCALE = 50;
export const MAX_UI_SCALE = 200;

export const UI_SCALE_CSS_VAR = '--wanderer-ui-scale';
export const UI_SCALE_CHANGE_EVENT = 'wanderer:ui-scale-change';

export const normalizeUiScale = (value: unknown): number => {
  const numericValue = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
  if (typeof numericValue !== 'number' || !Number.isFinite(numericValue)) {
    return DEFAULT_UI_SCALE;
  }

  return Math.round(Math.min(MAX_UI_SCALE, Math.max(MIN_UI_SCALE, numericValue)));
};

export const getUiScaleFactor = (uiScale: unknown): number => normalizeUiScale(uiScale) / 100;

export const readGlobalUiScale = (): number => {
  if (typeof document === 'undefined') {
    return DEFAULT_UI_SCALE;
  }

  const rawDataScale = document.documentElement.dataset.uiScale;
  if (rawDataScale != null && rawDataScale !== '') {
    return normalizeUiScale(rawDataScale);
  }

  const rawCssVar = document.documentElement.style.getPropertyValue(UI_SCALE_CSS_VAR);
  if (rawCssVar) {
    const parsedFactor = Number(rawCssVar);
    if (Number.isFinite(parsedFactor) && parsedFactor > 0) {
      return normalizeUiScale(parsedFactor * 100);
    }
  }

  return DEFAULT_UI_SCALE;
};

export const readActiveUiScaleFactor = (): number => getUiScaleFactor(readGlobalUiScale());

export const applyGlobalUiScale = (uiScale: unknown, options?: { notify?: boolean }): number => {
  const normalized = normalizeUiScale(uiScale);

  if (typeof document !== 'undefined') {
    const root = document.documentElement;
    root.dataset.uiScale = String(normalized);
    root.style.setProperty(UI_SCALE_CSS_VAR, String(normalized / 100));

    if (options?.notify !== false && typeof window !== 'undefined') {
      window.dispatchEvent(new CustomEvent(UI_SCALE_CHANGE_EVENT, { detail: { uiScale: normalized } }));
    }
  }

  return normalized;
};
