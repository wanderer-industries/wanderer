import { LabelsManager } from './labelsManager';

describe('LabelsManager drifters support', () => {
  it('returns null drifters and empty labels for empty input', () => {
    const manager = new LabelsManager('');
    expect(manager.drifters).toBeNull();
    expect(manager.list).toEqual([]);
    expect(manager.customLabel).toBe('');
  });

  it('parses and updates drifters while preserving labels and customLabel', () => {
    const manager = new LabelsManager(JSON.stringify({ customLabel: 'FARM', labels: ['a', '1'] }));
    expect(manager.drifters).toBeNull();

    manager.updateDrifters('single');
    expect(manager.drifters).toBe('single');
    expect(manager.driftersUpdatedAt).toEqual(expect.any(String));
    expect(Number.isNaN(new Date(manager.driftersUpdatedAt!).getTime())).toBe(false);

    const reparsed = new LabelsManager(manager.toString());
    expect(reparsed.drifters).toBe('single');
    expect(reparsed.driftersUpdatedAt).toBe(manager.driftersUpdatedAt);
    expect(reparsed.customLabel).toBe('FARM');
    expect(reparsed.list).toEqual(['a', '1']);
  });

  it('supports switching between single, multiple, and clearing drifters', () => {
    const manager = new LabelsManager('');
    manager.updateDrifters('multiple');
    expect(new LabelsManager(manager.toString()).drifters).toBe('multiple');

    manager.updateDrifters('single');
    expect(new LabelsManager(manager.toString()).drifters).toBe('single');

    manager.updateDrifters(null);
    expect(manager.drifters).toBeNull();
    expect(manager.driftersUpdatedAt).toBeNull();
    expect(new LabelsManager(manager.toString()).drifters).toBeNull();
    expect(new LabelsManager(manager.toString()).driftersUpdatedAt).toBeNull();
    expect(manager.toString()).toBe('{"customLabel":"","labels":[]}');
  });

  it('preserves drifters and driftersUpdatedAt when labels are cleared or customLabel is updated', () => {
    const updatedAt = '2026-12-13T21:58:05.000Z';
    const manager = new LabelsManager(
      JSON.stringify({ customLabel: 'OLD', labels: ['a'], drifters: 'multiple', driftersUpdatedAt: updatedAt }),
    );

    manager.clearLabels();
    manager.updateCustomLabel('NEW');

    const reparsed = new LabelsManager(manager.toString());
    expect(reparsed.drifters).toBe('multiple');
    expect(reparsed.driftersUpdatedAt).toBe(updatedAt);
    expect(reparsed.customLabel).toBe('NEW');
    expect(reparsed.list).toEqual([]);
  });

  it('ignores invalid drifters values and legacy comma-separated labels', () => {
    const invalidJson = new LabelsManager(
      JSON.stringify({
        customLabel: '',
        labels: ['b'],
        drifters: 'invalid',
        driftersUpdatedAt: '2026-12-13T21:58:05.000Z',
      }),
    );
    expect(invalidJson.drifters).toBeNull();
    expect(invalidJson.driftersUpdatedAt).toBeNull();
    expect(invalidJson.list).toEqual(['b']);

    const legacy = new LabelsManager('a,b');
    expect(legacy.drifters).toBeNull();
    expect(legacy.driftersUpdatedAt).toBeNull();
    expect(legacy.list).toEqual(['a', 'b']);
  });
});
