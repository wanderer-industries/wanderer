import clsx from 'clsx';
import styles from './WdSeparator.module.scss';

export interface WdSeparatorProps {
  label?: string;
  className?: string;
}

export const WdSeparator = ({ label, className }: WdSeparatorProps) => {
  return (
    <div
      role="separator"
      aria-label={label}
      aria-hidden={!label}
      className={clsx('flex min-w-0 items-center gap-3', className)}
    >
      {label && (
        <span className={clsx('shrink-0 text-[0.7rem] font-normal uppercase tracking-wider', styles.label)}>
          {label}
        </span>
      )}
      <span className={clsx('min-w-0 flex-1 border-t-2 border-dotted', styles.line)} />
    </div>
  );
};
