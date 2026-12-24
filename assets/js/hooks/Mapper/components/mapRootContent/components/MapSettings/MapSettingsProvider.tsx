import {
  createContext,
  Dispatch,
  ReactNode,
  SetStateAction,
  useCallback,
  useContext,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  SettingsListItem,
  UserSettings,
  UserSettingsRemote,
} from '@/hooks/Mapper/components/mapRootContent/components/MapSettings/types.ts';
import {
  DEFAULT_REMOTE_SETTINGS,
  UserSettingsRemoteList,
} from '@/hooks/Mapper/components/mapRootContent/components/MapSettings/constants.ts';
import { OutCommand } from '@/hooks/Mapper/types';
import { PrettySwitchbox } from '@/hooks/Mapper/components/mapRootContent/components/MapSettings/components';
import { Dropdown } from 'primereact/dropdown';
import { InputText } from 'primereact/inputtext';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import { WithChildren } from '@/hooks/Mapper/types/common.ts';

type MapSettingsContextType = {
  renderSettingItem: (item: SettingsListItem) => ReactNode;
  updateSetting: (prop: keyof UserSettings, value: boolean | number | string | Record<string, string>) => Promise<void>;
  setUserRemoteSettings: Dispatch<SetStateAction<UserSettingsRemote>>;
  settings: UserSettings;
};

const MapSettingsContext = createContext<MapSettingsContextType | undefined>(undefined);

export const MapSettingsProvider = ({ children }: WithChildren) => {
  const {
    outCommand,
    uiScale,
    updateUiScale,
    storedSettings: { interfaceSettings, setInterfaceSettings },
  } = useMapRootState();

  const [userRemoteSettings, setUserRemoteSettings] = useState<UserSettingsRemote>({
    ...DEFAULT_REMOTE_SETTINGS,
  });

  const mergedSettings: UserSettings = useMemo(() => {
    return {
      ...userRemoteSettings,
      ...interfaceSettings,
      uiScale,
    };
  }, [userRemoteSettings, interfaceSettings, uiScale]);

  const refVars = useRef({
    mergedSettings,
    userRemoteSettings,
    interfaceSettings,
    outCommand,
    setInterfaceSettings,
    updateUiScale,
  });
  refVars.current = {
    mergedSettings,
    userRemoteSettings,
    interfaceSettings,
    outCommand,
    setInterfaceSettings,
    updateUiScale,
  };

  const handleSettingChange = useCallback(
    async (prop: keyof UserSettings, value: boolean | number | string | Record<string, string>) => {
      const { userRemoteSettings, interfaceSettings, outCommand, setInterfaceSettings, updateUiScale } =
        refVars.current;

      if (prop === 'uiScale') {
        updateUiScale(Number(value));
        return;
      }

      if (UserSettingsRemoteList.includes(prop as any)) {
        const newRemoteSettings = {
          ...userRemoteSettings,
          [prop]: value,
        };
        await outCommand({
          type: OutCommand.updateUserSettings,
          data: newRemoteSettings,
        });
        setUserRemoteSettings(newRemoteSettings);
      } else {
        setInterfaceSettings({
          ...interfaceSettings,
          [prop]: value,
        });
      }
    },
    [],
  );

  const renderSettingItem = useCallback(
    (item: SettingsListItem) => {
      if (item.dependsOn) {
        const dependsOnValue = refVars.current.mergedSettings[item.dependsOn];
        if (!dependsOnValue) {
          return null;
        }
      }

      const currentValue = refVars.current.mergedSettings[item.prop];

      if (item.type === 'checkbox') {
        return (
          <PrettySwitchbox
            key={item.prop.toString()}
            label={item.label}
            checked={!!currentValue}
            setChecked={checked => handleSettingChange(item.prop, checked)}
          />
        );
      }

      if (item.type === 'dropdown' && item.options) {
        return (
          <div key={item.prop.toString()} className="grid grid-cols-[auto_1fr_auto] items-center">
            <label className="text-[var(--gray-200)] text-[0.8125rem] select-none">{item.label}:</label>
            <div className="border-b-2 border-dotted border-[#3f3f3f] h-px mx-3" />
            <Dropdown
              className="text-sm"
              value={currentValue}
              options={item.options}
              scrollHeight={item.dropdownScrollHeight}
              onChange={e => handleSettingChange(item.prop, e.value)}
              placeholder="Select a theme"
            />
          </div>
        );
      }

      if (item.type === 'range') {
        const value = Number(currentValue ?? item.defaultValue ?? item.min ?? 0);
        const showReset = item.defaultValue != null && value !== item.defaultValue;

        return (
          <div key={item.prop.toString()} className="flex flex-col gap-1 w-full py-1">
            <div className="flex items-center gap-3 w-full">
              <label className="text-[var(--gray-200)] text-[0.8125rem] select-none shrink-0">{item.label}:</label>
              <input
                aria-label={item.label}
                className="flex-1 min-w-0 accent-orange-400 cursor-pointer"
                type="range"
                min={item.min}
                max={item.max}
                step={item.step}
                value={value}
                onChange={event => handleSettingChange(item.prop, Number(event.target.value))}
              />
              <div className="flex items-center gap-1.5 shrink-0">
                <span className="text-[var(--gray-200)] text-[0.8125rem] tabular-nums w-[3.25rem] text-right">
                  {value}%
                </span>
                {showReset && (
                  <button
                    type="button"
                    aria-label={`Reset ${item.label}`}
                    title={`Reset to ${item.defaultValue}%`}
                    className="text-stone-400 hover:text-white text-[0.75rem] leading-none p-1"
                    onClick={() => handleSettingChange(item.prop, item.defaultValue!)}
                  >
                    <i className="pi pi-undo text-[0.6875rem]" aria-hidden="true" />
                  </button>
                )}
              </div>
            </div>
            {item.helperText && <small className="text-gray-400 text-xs">{item.helperText}</small>}
          </div>
        );
      }

      if (item.type === 'text') {
        return (
          <div key={item.prop.toString()} className="flex flex-col gap-1 w-full mt-2 mb-2">
            {item.label && <label className="text-[var(--gray-200)] text-[0.8125rem] select-none">{item.label}</label>}
            <InputText
              className="text-sm w-full"
              defaultValue={(currentValue as string) || ''}
              onBlur={e => handleSettingChange(item.prop, e.target.value)}
              placeholder={item.placeholder}
            />
            {item.helperText && <small className="text-gray-400 text-xs mt-1">{item.helperText}</small>}
          </div>
        );
      }

      return null;
    },
    [handleSettingChange],
  );

  return (
    <MapSettingsContext.Provider
      value={{ renderSettingItem, updateSetting: handleSettingChange, setUserRemoteSettings, settings: mergedSettings }}
    >
      {children}
    </MapSettingsContext.Provider>
  );
};

export const useMapSettings = () => {
  const context = useContext(MapSettingsContext);
  if (!context) {
    throw new Error('useMapSettings must be used within a MapSettingsProvider');
  }
  return context;
};
