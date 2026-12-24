import { MassState, SolarSystemStaticInfoRaw, TimeStatus } from '@/hooks/Mapper/types';

export enum SignatureGroup {
  CosmicSignature = 'Cosmic Signature',
  Wormhole = 'Wormhole',
  GasSite = 'Gas Site',
  RelicSite = 'Relic Site',
  DataSite = 'Data Site',
  OreSite = 'Ore Site',
  CombatSite = 'Combat Site',
}

export enum SignatureKind {
  CosmicSignature = 'Cosmic Signature',
  CosmicAnomaly = 'Cosmic Anomaly',
  Structure = 'Structure',
  Ship = 'Ship',
  Deployable = 'Deployable',
  Drone = 'Drone',
  Starbase = 'Starbase',
}

export type GroupType = {
  id: string;
  icon: string;
  w: number;
  h: number;
};

export type SignatureCustomInfo = {
  destType?: string;
  k162Type?: string;
  time_status?: TimeStatus;
  isCrit?: boolean;
  mass_status?: MassState;
  bookmark_index?: number;
  bookmark_index_chained?: string;
  bookmark_index_chained_letters?: string;
};

export type SystemSignature = {
  eve_id: string;
  character_eve_id?: string;
  character_name?: string;
  kind: SignatureKind;
  name: string;
  // SignatureCustomInfo
  custom_info?: string;
  description?: string;
  group: SignatureGroup;
  type: string;
  linked_system?: SolarSystemStaticInfoRaw;
  inserted_at?: string;
  updated_at?: string;
  deleted?: boolean;
  temporary_name?: string;
};

export interface ExtendedSystemSignature extends SystemSignature {
  pendingDeletion?: boolean;
  pendingAddition?: boolean;
  pendingUntil?: number;
  finalTimeoutId?: number;
  deleted?: boolean;
}

export enum SignatureKindENG {
  CosmicSignature = 'Cosmic Signature',
  CosmicAnomaly = 'Cosmic Anomaly',
  Structure = 'Structure',
  Ship = 'Ship',
  Deployable = 'Deployable',
  Drone = 'Drone',
  Starbase = 'Starbase',
}

export enum SignatureKindRU {
  CosmicSignature = 'Скрытый сигнал',
  CosmicAnomaly = 'Космическая аномалия',
  Structure = 'Сооружение',
  Ship = 'Корабль',
  Deployable = 'Полевые блоки',
  Drone = 'Дрон',
  Starbase = 'Starbase',
}

export enum SignatureKindFR {
  CosmicSignature = 'Signature cosmique (type)',
  CosmicAnomaly = 'Anomalie cosmique',
  Structure = 'Structure',
  Ship = 'Vaisseau',
  Deployable = 'Déployable',
  Drone = 'Drone',
  Starbase = 'Base stellaire',
}

export enum SignatureKindDE {
  CosmicSignature = 'Kosmische Signatur (typ)',
  CosmicAnomaly = 'Kosmische Anomalie',
  Structure = 'Struktur',
  Ship = 'Schiff',
  Deployable = 'Mobile Struktur',
  Drone = 'Drohne',
  Starbase = 'Sternenbasis',
}

export enum SignatureKindKO {
  CosmicSignature = '코즈믹 시그니처',
  CosmicAnomaly = '코즈믹 어노말리',
  Structure = '구조물',
  Ship = '함선',
  Deployable = '전개물',
  Drone = '드론',
  Starbase = '스타베이스',
}

export enum SignatureGroupENG {
  CosmicSignature = 'Cosmic Signature',
  Wormhole = 'Wormhole',
  GasSite = 'Gas Site',
  RelicSite = 'Relic Site',
  DataSite = 'Data Site',
  OreSite = 'Ore Site',
  CombatSite = 'Combat Site',
}

export enum SignatureGroupRU {
  CosmicSignature = 'Скрытый сигнал',
  Wormhole = 'Червоточина',
  GasSite = 'Газовый район',
  RelicSite = 'Археологический район',
  DataSite = 'Информационный район',
  OreSite = 'Астероидный район',
  CombatSite = 'Боевой район',
}

export enum SignatureGroupFR {
  CosmicSignature = 'Signature cosmique (groupe)',
  Wormhole = 'Trou de ver',
  GasSite = 'Site de collecte de gaz',
  RelicSite = 'Site de reliques',
  DataSite = 'Site de données',
  OreSite = 'Site de minerai',
  CombatSite = 'Site de combat',
}

export enum SignatureGroupDE {
  CosmicSignature = 'Kosmische Signatur (gruppe)',
  Wormhole = 'Wurmloch',
  GasSite = 'Gasgebiet',
  RelicSite = 'Reliktgebiet',
  DataSite = 'Datengebiet',
  OreSite = 'Mineraliengebiet',
  CombatSite = 'Kampfgebiet',
}

export enum SignatureGroupKO {
  CosmicSignature = '코즈믹 시그니처',
  Wormhole = '웜홀',
  GasSite = '가스 사이트',
  RelicSite = '유물 사이트',
  DataSite = '데이터 사이트',
  OreSite = '채광 사이트',
  CombatSite = '전투 사이트',
}
