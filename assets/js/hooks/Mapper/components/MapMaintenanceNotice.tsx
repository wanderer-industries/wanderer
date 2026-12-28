import clsx from 'clsx';
import { TOPBAR_CLASS_NAME } from './topbar/constants';

export type MapMaintenanceNoticeProps = Record<string, never>;

export const MapMaintenanceNotice = (_props: MapMaintenanceNoticeProps) => (
  <div className="fixed inset-y-0 left-14 right-0 z-10 flex items-center justify-center bg-neutral-950 p-6">
    <div aria-hidden="true" className={clsx(TOPBAR_CLASS_NAME, 'absolute inset-x-0 top-0')} />
    <section className="w-full max-w-md rounded-lg border border-dashed border-orange-300/25 bg-neutral-900/60 px-8 py-10 text-center">
      <span
        className="mx-auto flex h-14 w-14 items-center justify-center rounded-xl bg-orange-300/10 text-orange-200"
        aria-hidden="true"
      >
        <i className="pi pi-wrench text-2xl" />
      </span>
      <h1 className="mt-5 text-lg font-semibold text-neutral-100">Map under maintenance</h1>
      <p className="mt-2 text-sm font-normal leading-6 text-neutral-400">
        This map is temporarily paused. Contact a map administrator for details.
      </p>
      <p className="mt-2 text-xs font-normal leading-5 text-neutral-500">
        The map will reload automatically when maintenance is complete.
      </p>
      <a
        href="/maps"
        className="mt-6 inline-flex h-9 items-center justify-center rounded border border-neutral-700 px-4 text-sm font-semibold text-sky-400 transition-colors hover:border-sky-400/50 hover:bg-neutral-800"
      >
        Back to Maps
      </a>
    </section>
  </div>
);
