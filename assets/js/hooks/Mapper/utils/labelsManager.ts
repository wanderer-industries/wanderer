export type DrifterPresence = 'single' | 'multiple';

export type LabelsType = {
  customLabel: string;
  labels: string[];
  drifters?: DrifterPresence;
  driftersUpdatedAt?: string;
};

export class LabelsManager {
  protected labelsRaw: string;
  protected parsedLabels: LabelsType = {
    labels: [],
    customLabel: '',
  };
  constructor(labels: string) {
    this.labelsRaw = labels;
    this.parsedLabels = this.parse();
  }

  parse(): LabelsType {
    if (!this.labelsRaw) {
      return {
        customLabel: '',
        labels: [],
      };
    }

    try {
      const parsed = JSON.parse(this.labelsRaw) as Partial<LabelsType> | null;
      if (!parsed || typeof parsed !== 'object') {
        return {
          customLabel: '',
          labels: [],
        };
      }

      const drifters = parsed.drifters === 'single' || parsed.drifters === 'multiple' ? parsed.drifters : undefined;
      const driftersUpdatedAt =
        drifters && typeof parsed.driftersUpdatedAt === 'string' && parsed.driftersUpdatedAt.length > 0
          ? parsed.driftersUpdatedAt
          : undefined;

      return {
        customLabel: typeof parsed.customLabel === 'string' ? parsed.customLabel : '',
        labels: Array.isArray(parsed.labels) ? parsed.labels.filter(Boolean) : [],
        ...(drifters ? { drifters } : {}),
        ...(driftersUpdatedAt ? { driftersUpdatedAt } : {}),
      };
    } catch (err) {
      return {
        customLabel: '',
        labels: this.labelsRaw.split(',').filter(Boolean),
      };
    }
  }

  parse2(): LabelsType {
    if (this.labelsRaw.length === 0) {
      return {
        labels: [],
        customLabel: '',
      };
    }

    const [labels, customLabel] = this.labelsRaw.split(':');
    return {
      labels: labels.split(','),
      customLabel: customLabel ?? '',
    };
  }

  toString() {
    return JSON.stringify(this.parsedLabels);
  }

  toString2() {
    return `${this.parsedLabels.labels.join(',')}`;
  }

  valueOf() {
    return this.toString();
  }

  updateCustomLabel(label: string) {
    this.parsedLabels.customLabel = label;
  }

  updateDrifters(drifters: DrifterPresence | null) {
    if (drifters === 'single' || drifters === 'multiple') {
      this.parsedLabels.drifters = drifters;
      this.parsedLabels.driftersUpdatedAt = new Date().toISOString();
    } else {
      delete this.parsedLabels.drifters;
      delete this.parsedLabels.driftersUpdatedAt;
    }
  }

  addLabels(labels: string[]) {
    this.parsedLabels.labels = [...new Set([...this.parsedLabels.labels, ...labels])];
  }

  delLabels(labels: string[]) {
    this.parsedLabels.labels = this.parsedLabels.labels.filter(x => !labels.includes(x));
  }

  hasLabel(label: string) {
    return this.parsedLabels.labels?.includes(label);
  }

  toggleLabel(label: string) {
    if (this.parsedLabels.labels.includes(label)) {
      this.delLabels([label]);
    } else {
      this.addLabels([label]);
    }
  }

  clearLabels() {
    this.parsedLabels.labels = [];
  }

  get customLabel() {
    return this.parsedLabels.customLabel;
  }

  get list() {
    return this.parsedLabels.labels;
  }

  get drifters(): DrifterPresence | null {
    return this.parsedLabels.drifters ?? null;
  }

  get driftersUpdatedAt(): string | null {
    return this.parsedLabels.drifters ? (this.parsedLabels.driftersUpdatedAt ?? null) : null;
  }
}
