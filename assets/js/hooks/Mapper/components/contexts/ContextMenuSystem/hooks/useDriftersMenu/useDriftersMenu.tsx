import { MenuItem } from 'primereact/menuitem';
import { PrimeIcons } from 'primereact/api';
import { useCallback, useRef } from 'react';
import { SolarSystemRawType } from '@/hooks/Mapper/types';
import { getSystemById } from '@/hooks/Mapper/helpers';
import clsx from 'clsx';
import { GRADIENT_MENU_ACTIVE_CLASSES } from '@/hooks/Mapper/constants.ts';
import { DrifterPresence, LabelsManager } from '@/hooks/Mapper/utils/labelsManager.ts';
import { DrifterIcon } from '@/hooks/Mapper/icons';
import { DrifterIndicator } from '@/hooks/Mapper/components/map/components/DrifterIndicator';
import { supportsDrifters } from '@/hooks/Mapper/components/map/helpers';
import { getSystemStaticInfo } from '@/hooks/Mapper/mapRootProvider/hooks/useLoadSystemStatic';

const MENU_ICON_CLASS = 'mr-1 relative left-[-0.125rem] shrink-0';

export const useDriftersMenu = (
  systems: SolarSystemRawType[],
  systemId: string | undefined,
  onSystemLabels: (val: string) => void,
): (() => MenuItem[]) => {
  const ref = useRef({ onSystemLabels, systemId, systems });
  ref.current = { onSystemLabels, systemId, systems };

  return useCallback(() => {
    const { onSystemLabels, systemId, systems } = ref.current;
    const system = systemId ? getSystemById(systems, systemId) : undefined;
    const systemStaticInfo = systemId ? getSystemStaticInfo(systemId) : undefined;

    if (!system || !supportsDrifters(systemStaticInfo?.system_class, systemStaticInfo?.is_shattered)) {
      return [];
    }

    const labels = new LabelsManager(system.labels ?? '');
    const currentDrifters = labels.drifters;

    const updateDrifters = (value: DrifterPresence | null) => {
      const nextLabels = new LabelsManager(system.labels ?? '');
      nextLabels.updateDrifters(value);
      onSystemLabels(nextLabels.toString());
    };

    return [
      {
        label: 'Drifters in system',
        icon: <DrifterIcon className={clsx(MENU_ICON_CLASS, '!w-[0.9375rem] !h-[0.9375rem]')} />,
        className: clsx({ [GRADIENT_MENU_ACTIVE_CLASSES]: Boolean(currentDrifters) }),
        items: [
          ...(currentDrifters
            ? [
                {
                  label: 'Clear',
                  icon: PrimeIcons.BAN,
                  command: () => updateDrifters(null),
                },
              ]
            : []),
          {
            label: '1',
            icon: <DrifterIcon className={clsx(MENU_ICON_CLASS, '!w-[0.875rem] !h-[0.875rem]')} />,
            command: () => updateDrifters('single'),
            className: clsx({ [GRADIENT_MENU_ACTIVE_CLASSES]: currentDrifters === 'single' }),
          },
          {
            label: 'Multiple',
            icon: (
              <DrifterIndicator
                drifters="multiple"
                showTooltip={false}
                className={MENU_ICON_CLASS}
                iconClassName="!w-[0.875rem] !h-[0.875rem]"
                badgeClassName="!text-[0.625rem] !ml-[0.0625rem]"
              />
            ),
            command: () => updateDrifters('multiple'),
            className: clsx({ [GRADIENT_MENU_ACTIVE_CLASSES]: currentDrifters === 'multiple' }),
          },
        ],
      },
    ];
  }, []);
};
