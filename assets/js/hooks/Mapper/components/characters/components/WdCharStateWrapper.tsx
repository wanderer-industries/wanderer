import clsx from 'clsx';
import { PrimeIcons } from 'primereact/api';
import { isDocked } from '@/hooks/Mapper/helpers/isDocked.ts';
import classes from './WdCharStateWrapper.module.scss';
import { WithChildren } from '@/hooks/Mapper/types/common.ts';
import { LocationRaw } from '@/hooks/Mapper/types';

type WdCharStateWrapperProps = {
  eve_id: string;
  isExpired?: boolean;
  isMain?: boolean;
  isFollowing?: boolean;
  location: LocationRaw | null;
  isOnline: boolean;
} & WithChildren;

export const WdCharStateWrapper = ({
  location,
  isOnline,
  isMain,
  isFollowing,
  isExpired,
  children,
}: WdCharStateWrapperProps) => {
  return (
    <div
      className={clsx(
        'overflow-hidden relative',
        'flex w-[2.1875rem] h-[2.1875rem] rounded-[4px] border-[1px] border-solid bg-transparent cursor-pointer',
        'transition-colors duration-250 hover:bg-stone-300/90',
        {
          ['border-stone-800/90']: !isExpired && !isOnline,
          ['border-lime-600/70']: !isExpired && isOnline,
          ['border-red-600/70']: isExpired,
        },
      )}
    >
      {isMain && (
        <span
          className={clsx(
            'absolute top-[0.125rem] left-[1.375rem] w-[0.5625rem] h-[0.5625rem]',
            'text-yellow-500 text-[0.5625rem] rounded-[1px] z-10',
            'pi',
            PrimeIcons.STAR_FILL,
          )}
        />
      )}
      {isFollowing && (
        <span
          className={clsx(
            'absolute top-[1.4375rem] left-[1.375rem] w-[0.625rem] h-[0.625rem]',
            'text-sky-300 text-[0.625rem] rounded-[1px] z-10',
            'pi pi-angle-double-right',
          )}
        />
      )}
      {isDocked(location) && <div className={classes.Docked} />}
      {isExpired && (
        <span
          className={clsx(
            'absolute top-[0.25rem] left-[0.25rem] w-[0.625rem] h-[0.625rem]',
            'text-red-400 text-[0.625rem] rounded-[1px] z-10',
            'pi pi-exclamation-triangle',
          )}
        />
      )}

      {children}
    </div>
  );
};
