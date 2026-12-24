import { useCallback, useEffect, useRef, useState } from 'react';
import { OutCommand, OutCommandHandler } from '@/hooks/Mapper/types';
import {
  applyGlobalUiScale,
  getUiScaleFactor,
  normalizeUiScale,
  readGlobalUiScale,
  UI_SCALE_CHANGE_EVENT,
} from '@/hooks/Mapper/mapRootProvider/uiScale.ts';

const SAVE_DEBOUNCE_MS = 250;

export const useGlobalUiScaleFactor = (): number => {
  const [uiScale, setUiScale] = useState<number>(() => readGlobalUiScale());

  useEffect(() => {
    const syncFromDom = (event: Event) => {
      const next = (event as CustomEvent<{ uiScale?: number }>).detail?.uiScale;
      setUiScale(normalizeUiScale(next ?? readGlobalUiScale()));
    };

    window.addEventListener(UI_SCALE_CHANGE_EVENT, syncFromDom);
    return () => {
      window.removeEventListener(UI_SCALE_CHANGE_EVENT, syncFromDom);
    };
  }, []);

  return getUiScaleFactor(uiScale);
};

export const useUserUiScale = (outCommand: OutCommandHandler) => {
  const [uiScale, setUiScale] = useState<number>(() => readGlobalUiScale());
  const pendingScaleRef = useRef<number | null>(null);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const outCommandRef = useRef(outCommand);
  outCommandRef.current = outCommand;

  useEffect(() => {
    const syncFromDom = (event: Event) => {
      const next = (event as CustomEvent<{ uiScale?: number }>).detail?.uiScale;
      setUiScale(normalizeUiScale(next ?? readGlobalUiScale()));
    };

    window.addEventListener(UI_SCALE_CHANGE_EVENT, syncFromDom);
    return () => {
      window.removeEventListener(UI_SCALE_CHANGE_EVENT, syncFromDom);
    };
  }, []);

  useEffect(() => {
    return () => {
      if (timerRef.current) {
        clearTimeout(timerRef.current);
        timerRef.current = null;
      }

      if (pendingScaleRef.current != null) {
        const pending = pendingScaleRef.current;
        pendingScaleRef.current = null;
        void outCommandRef.current({
          type: OutCommand.updateUserUiScale,
          data: { ui_scale: pending },
        });
      }
    };
  }, []);

  const updateUiScale = useCallback((nextScale: number) => {
    const normalized = applyGlobalUiScale(nextScale);
    setUiScale(normalized);
    pendingScaleRef.current = normalized;

    if (timerRef.current) {
      clearTimeout(timerRef.current);
    }

    timerRef.current = setTimeout(() => {
      timerRef.current = null;
      const toSave = pendingScaleRef.current;
      pendingScaleRef.current = null;
      if (toSave != null) {
        void outCommandRef.current({
          type: OutCommand.updateUserUiScale,
          data: { ui_scale: toSave },
        });
      }
    }, SAVE_DEBOUNCE_MS);
  }, []);

  return { uiScale, updateUiScale };
};
