import {
  CONNECTIONS_CHECKBOXES_PROPS,
  DOTLAN_BEHAVIOR_SETTING,
  MINI_MAP_PLACEMENT,
  PINGS_PLACEMENT,
  SYSTEMS_CHECKBOXES_PROPS,
  THEME_SETTING,
  UI_CHECKBOXES_PROPS,
} from '@/hooks/Mapper/components/mapRootContent/components/MapSettings/constants.ts';
import { useMapSettings } from '@/hooks/Mapper/components/mapRootContent/components/MapSettings/MapSettingsProvider.tsx';
import { SettingsListItem } from '@/hooks/Mapper/components/mapRootContent/components/MapSettings/types.ts';
import { useCallback } from 'react';
import { TooltipPosition, WdButton, WdSeparator, WdTooltipWrapper } from '@/hooks/Mapper/components/ui-kit';
import { ConfirmPopup } from 'primereact/confirmpopup';
import { useConfirmPopup } from '@/hooks/Mapper/hooks';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import clsx from 'clsx';
import styles from '../MapSettings.module.scss';

export interface CommonSettingsProps {}

// eslint-disable-next-line no-empty-pattern
export const CommonSettings = ({}: CommonSettingsProps) => {
  const { renderSettingItem } = useMapSettings();
  const {
    storedSettings: { resetSettings },
  } = useMapRootState();

  const { cfShow, cfHide, cfVisible, cfRef } = useConfirmPopup();

  const renderSettingsList = useCallback(
    (list: SettingsListItem[]) => {
      return list.map(renderSettingItem);
    },
    [renderSettingItem],
  );

  const handleResetSettings = useCallback(() => resetSettings(), [resetSettings]);

  return (
    <div className="custom-scrollbar flex h-full min-h-0 flex-col gap-5 overflow-y-auto pb-2 pr-2">
      <section aria-label="Interface" className="flex min-w-0 shrink-0 flex-col gap-1">
        <WdSeparator label="Interface" className="mb-2" />
        {renderSettingsList(UI_CHECKBOXES_PROPS)}
        <div className="mt-2 flex flex-col gap-1">
          {renderSettingItem(MINI_MAP_PLACEMENT)}
          {renderSettingItem(PINGS_PLACEMENT)}
          {renderSettingItem(THEME_SETTING)}
        </div>
      </section>

      <section aria-label="Systems" className="flex min-w-0 shrink-0 flex-col gap-1">
        <WdSeparator label="Systems" className="mb-2" />
        {renderSettingsList(SYSTEMS_CHECKBOXES_PROPS)}
        <div className={clsx('mt-2', styles.dotlanSetting)}>{renderSettingItem(DOTLAN_BEHAVIOR_SETTING)}</div>
      </section>

      <section aria-label="Connections" className="flex min-w-0 shrink-0 flex-col gap-1">
        <WdSeparator label="Connections" className="mb-2" />
        {renderSettingsList(CONNECTIONS_CHECKBOXES_PROPS)}
      </section>

      <div className="mt-auto flex shrink-0 justify-end">
        <WdTooltipWrapper content="This dangerous action. And can not be undone" position={TooltipPosition.top}>
          <WdButton
            className="py-[4px]"
            onClick={cfShow}
            outlined
            size="small"
            severity="danger"
            label="Reset Settings"
          />
        </WdTooltipWrapper>
      </div>

      <ConfirmPopup
        target={cfRef.current}
        visible={cfVisible}
        onHide={cfHide}
        message="All settings for this map will be reset to default."
        icon="pi pi-exclamation-triangle"
        accept={handleResetSettings}
      />
    </div>
  );
};
