import {
  applyGlobalUiScale,
  DEFAULT_UI_SCALE,
  getUiScaleFactor,
  MAX_UI_SCALE,
  MIN_UI_SCALE,
  normalizeUiScale,
  readActiveUiScaleFactor,
  readGlobalUiScale,
  UI_SCALE_CSS_VAR,
} from './uiScale.ts';

describe('uiScale', () => {
  beforeEach(() => {
    delete document.documentElement.dataset.uiScale;
    document.documentElement.style.removeProperty(UI_SCALE_CSS_VAR);
  });

  it('normalizes valid values and clamps out-of-range inputs', () => {
    expect(normalizeUiScale(125)).toBe(125);
    expect(normalizeUiScale(124.6)).toBe(125);
    expect(normalizeUiScale('150')).toBe(150);
    expect(normalizeUiScale(10)).toBe(MIN_UI_SCALE);
    expect(normalizeUiScale(500)).toBe(MAX_UI_SCALE);
  });

  it('falls back to default for non-numeric or non-finite values', () => {
    expect(normalizeUiScale(undefined)).toBe(DEFAULT_UI_SCALE);
    expect(normalizeUiScale('')).toBe(DEFAULT_UI_SCALE);
    expect(normalizeUiScale('abc')).toBe(DEFAULT_UI_SCALE);
    expect(normalizeUiScale(Number.NaN)).toBe(DEFAULT_UI_SCALE);
    expect(normalizeUiScale(Number.POSITIVE_INFINITY)).toBe(DEFAULT_UI_SCALE);
  });

  it('computes normalized scale factors', () => {
    expect(getUiScaleFactor(100)).toBe(1);
    expect(getUiScaleFactor(150)).toBe(1.5);
    expect(getUiScaleFactor(25)).toBe(0.5);
    expect(getUiScaleFactor(undefined)).toBe(1);
  });

  it('applies and reads global UI scale on documentElement', () => {
    expect(readGlobalUiScale()).toBe(DEFAULT_UI_SCALE);
    expect(readActiveUiScaleFactor()).toBe(1);

    const applied = applyGlobalUiScale(80);
    expect(applied).toBe(80);
    expect(document.documentElement.dataset.uiScale).toBe('80');
    expect(document.documentElement.style.getPropertyValue(UI_SCALE_CSS_VAR)).toBe('0.8');
    expect(readGlobalUiScale()).toBe(80);
    expect(readActiveUiScaleFactor()).toBe(0.8);
  });
});
