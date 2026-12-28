import { TooltipPosition, WdButton, WdImageSize, WdImgButton } from '@/hooks/Mapper/components/ui-kit';
import { getSystemById } from '@/hooks/Mapper/helpers';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import { useIsIntelInherited } from '@/hooks/Mapper/hooks';
import { useMapGetOption } from '@/hooks/Mapper/mapRootProvider/hooks/api';
import { getSystemStaticInfo } from '@/hooks/Mapper/mapRootProvider/hooks/useLoadSystemStatic';
import { OutCommand } from '@/hooks/Mapper/types';
import { LabelsManager } from '@/hooks/Mapper/utils/labelsManager.ts';
import { Dialog } from 'primereact/dialog';
import { IconField } from 'primereact/iconfield';
import { InputText } from 'primereact/inputtext';
import { useCallback, useEffect, useRef, useState } from 'react';
import { MarkdownEditor } from '@/hooks/Mapper/components/mapInterface/components/MarkdownEditor';
import { SYSTEM_CUSTOM_LABEL_MAX_LENGTH } from '@/hooks/Mapper/constants/system.ts';

interface SystemSettingsDialog {
  systemId: string;
  visible: boolean;
  setVisible: (visible: boolean) => void;
}

export const SystemSettingsDialog = ({ systemId, visible, setVisible }: SystemSettingsDialog) => {
  const {
    data: { systems, systemCustomLabelMaxLength },
    outCommand,
  } = useMapRootState();

  const isTempSystemNameEnabled = useMapGetOption('show_temp_system_name') === 'true';
  // Only systems the source map also has are intel-owned; the rest of this
  // map's systems stay editable.
  const hasIntelSource = useIsIntelInherited(systemId);

  const system = getSystemById(systems, systemId);
  const systemStaticInfo = getSystemStaticInfo(systemId);

  const [name, setName] = useState('');
  const [label, setLabel] = useState('');
  const [temporaryName, setTemporaryName] = useState('');
  const [description, setDescription] = useState('');
  const inputRef = useRef<HTMLInputElement>();

  const ref = useRef({
    name,
    description,
    temporaryName,
    label,
    outCommand,
    systemId,
    system,
    systemStaticInfo,
    hasIntelSource,
  });
  ref.current = {
    name,
    description,
    label,
    temporaryName,
    outCommand,
    systemId,
    system,
    systemStaticInfo,
    hasIntelSource,
  };

  const handleSave = useCallback(
    (e?: React.FormEvent) => {
      if (e) e.preventDefault();
      const {
        name,
        description,
        label,
        temporaryName,
        outCommand,
        systemId,
        system,
        systemStaticInfo,
        hasIntelSource,
      } = ref.current;

      // The Save button is disabled under an intel source, but the form still
      // submits on Enter — drop the write here rather than let it reach the server.
      if (hasIntelSource) {
        return;
      }

      const outLabel = new LabelsManager(system?.labels ?? '');
      outLabel.updateCustomLabel(label);

      outCommand({
        type: OutCommand.updateSystemLabels,
        data: {
          system_id: systemId,
          value: outLabel.toString(),
        },
      });

      outCommand({
        type: OutCommand.updateSystemTemporaryName,
        data: {
          system_id: systemId,
          value: temporaryName,
        },
      });

      outCommand({
        type: OutCommand.updateSystemName,
        data: {
          system_id: systemId,
          value: name.trim() || systemStaticInfo?.solar_system_name,
        },
      });

      outCommand({
        type: OutCommand.updateSystemDescription,
        data: {
          system_id: systemId,
          value: description,
        },
      });

      setVisible(false);
    },
    [setVisible],
  );

  const handleResetSystemName = useCallback(() => {
    const { systemStaticInfo } = ref.current;
    if (!systemStaticInfo) {
      return;
    }
    setName(systemStaticInfo.solar_system_name);
  }, []);

  const onShow = useCallback(() => {
    inputRef.current?.focus();
  }, []);

  const handleInput = useCallback((e: any) => {
    e.target.value = e.target.value.toUpperCase().replace(/[^A-Z0-9\-[\](){}]/g, '');
  }, []);

  // Attention: this effect should be call only on mount.
  useEffect(() => {
    const { system } = ref.current;
    if (!system) {
      return;
    }

    const labels = new LabelsManager(system.labels || '');

    setName(system.name || '');
    setLabel(labels.customLabel);
    setTemporaryName(system.temporary_name || '');
    setDescription(system.description || '');
  }, []);

  return (
    <Dialog
      header="System settings"
      visible={visible}
      draggable={true}
      style={{ width: '450px' }}
      onShow={onShow}
      onHide={() => {
        if (!visible) {
          return;
        }

        setVisible(false);
      }}
    >
      <form onSubmit={handleSave} action="#">
        <div className="flex flex-col gap-3 px-2">
          {hasIntelSource && (
            <div className="text-stone-400 text-[11px] bg-blue-900/20 border border-blue-500/30 rounded px-2 py-1">
              <i className="pi pi-info-circle mr-1" />
              These fields are managed by the intel source map and cannot be edited here.
            </div>
          )}
          <div className="flex flex-col gap-2">
            <div className="flex flex-col gap-1">
              <label htmlFor="username">Custom name</label>

              <IconField>
                {!hasIntelSource && name !== systemStaticInfo?.solar_system_name && (
                  <WdImgButton
                    className="pi pi-undo"
                    textSize={WdImageSize.large}
                    tooltip={{
                      content: 'Reset system name',
                      className: 'pi p-input-icon',
                      position: TooltipPosition.top,
                    }}
                    onClick={handleResetSystemName}
                  />
                )}
                <InputText
                  id="name"
                  aria-describedby="name"
                  autoComplete="off"
                  value={name}
                  disabled={hasIntelSource}
                  // @ts-expect-error
                  ref={inputRef}
                  onChange={e => setName(e.target.value)}
                />
              </IconField>
            </div>

            <div className="flex flex-col gap-1">
              <label htmlFor="label">Custom label</label>

              <IconField>
                {!hasIntelSource && label !== '' && (
                  <WdImgButton
                    className="pi pi-trash text-red-400"
                    textSize={WdImageSize.large}
                    tooltip={{
                      content: 'Remove custom label',
                      className: 'pi p-input-icon',
                      position: TooltipPosition.top,
                    }}
                    onClick={() => setLabel('')}
                  />
                )}
                <InputText
                  id="label"
                  aria-describedby="label"
                  autoComplete="off"
                  value={label}
                  maxLength={systemCustomLabelMaxLength ?? SYSTEM_CUSTOM_LABEL_MAX_LENGTH}
                  disabled={hasIntelSource}
                  onChange={e => setLabel(e.target.value)}
                  onInput={handleInput}
                />
              </IconField>
            </div>

            {isTempSystemNameEnabled && (
              <div className="flex flex-col gap-1">
                <label htmlFor="username">Temporary Name</label>

                <IconField>
                  {!hasIntelSource && temporaryName !== '' && (
                    <WdImgButton
                      className="pi pi-trash text-red-400"
                      textSize={WdImageSize.large}
                      tooltip={{
                        content: 'Remove temporary name',
                        className: 'pi p-input-icon',
                        position: TooltipPosition.top,
                      }}
                      onClick={() => setTemporaryName('')}
                    />
                  )}
                  <InputText
                    id="temporaryName"
                    aria-describedby="temporaryName"
                    autoComplete="off"
                    value={temporaryName}
                    maxLength={12}
                    disabled={hasIntelSource}
                    onChange={e => setTemporaryName(e.target.value)}
                  />
                </IconField>
              </div>
            )}

            <div className="flex flex-col gap-1">
              <label htmlFor="username">Description</label>
              <div className="h-[200px]">
                <MarkdownEditor
                  value={description}
                  onChange={e => setDescription(e)}
                  height="180px"
                  readOnly={hasIntelSource}
                />
              </div>
            </div>
          </div>

          <div className="flex gap-2 justify-end">
            <WdButton onClick={handleSave} outlined size="small" label="Save" type="submit" disabled={hasIntelSource} />
          </div>
        </div>
      </form>
    </Dialog>
  );
};
