import { SystemView } from '@/hooks/Mapper/components/ui-kit/SystemView';
import { WdButton } from '@/hooks/Mapper/components/ui-kit/WdButton.tsx';
import { WdDialog } from '@/hooks/Mapper/components/ui-kit/WdDialog.tsx';
import clsx from 'clsx';
import styles from './WdSystemSelectionDialog.module.scss';

export interface WdSystemSelectionDialogProps {
  visible: boolean;
  selectedSystemIds: number[];
  title?: string;
  onAdd: () => void;
  onRemove: (systemId: number) => void;
  onApply: () => void;
  onHide: () => void;
}

export const WdSystemSelectionDialog = ({
  visible,
  selectedSystemIds,
  title = 'Select systems',
  onAdd,
  onRemove,
  onApply,
  onHide,
}: WdSystemSelectionDialogProps) => {
  return (
    <WdDialog
      header={title}
      visible={visible}
      draggable={false}
      className="h-[460px] w-[420px]"
      contentClassName="min-h-0 flex-1 overflow-hidden !p-0"
      onHide={onHide}
    >
      <div className="flex h-full min-h-0 flex-col gap-3 p-3">
        <div className="flex justify-end">
          <WdButton label="Add system" icon="pi pi-plus" size="small" text className="px-1 py-[4px]" onClick={onAdd} />
        </div>

        <div
          className={clsx(
            'custom-scrollbar flex min-h-0 flex-1 flex-col gap-1 overflow-auto rounded-sm border p-1',
            styles.systemsList,
          )}
        >
          {selectedSystemIds.map(systemId => (
            <div
              key={systemId}
              className={clsx(
                'flex shrink-0 items-center justify-between rounded-sm border px-3 py-1.5 text-xs',
                styles.systemRow,
              )}
            >
              <SystemView systemId={systemId.toString()} showCustomName hideRegion compact />
              <button
                type="button"
                className={clsx('pi pi-trash shrink-0 text-xs', styles.removeButton)}
                aria-label="Remove system"
                onClick={() => onRemove(systemId)}
              />
            </div>
          ))}
        </div>

        <div className="mt-auto flex shrink-0 justify-end gap-2 pt-1">
          <WdButton label="Cancel" size="small" text className="py-[4px]" onClick={onHide} />
          <WdButton label="Apply" size="small" outlined className="py-[4px]" onClick={onApply} />
        </div>
      </div>
    </WdDialog>
  );
};
