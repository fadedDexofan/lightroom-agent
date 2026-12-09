import { describe, it, expect } from 'vitest';
import { SERVER_INSTRUCTIONS } from '../../src/cli/server-instructions.js';
import { TOOL_CONTRACTS } from '../../src/tools/tool-contracts.js';

describe('server instructions', () => {
  const guardedParagraph = SERVER_INSTRUCTIONS.split('\n\n').find((paragraph) =>
    paragraph.startsWith('Guarded mask writes'),
  );

  it.each(
    TOOL_CONTRACTS.filter((contract) => contract.preflight === 'get_mask_write_admission').map(
      (contract) => contract.name,
    ),
  )('names %s among the guarded writes', (name) => {
    expect(guardedParagraph).toContain(name);
  });

  it('names applying a plug-in preset with masks among the guarded mask writes', () => {
    expect(guardedParagraph).toMatch(
      /Guarded mask writes \([^)]*apply_develop_preset with a plug-in preset that carries masks/,
    );
  });

  it('limits the mask rollback to the writes that restore masks and states the preset exception', () => {
    expect(guardedParagraph).toContain('All guarded mask writes but the preset leave every other mask');
    expect(guardedParagraph).toContain(
      "A preset's masks replace every mask on the photo (a photo that holds masks is refused unless replace_masks is true), and a read-back mismatch is unknown with nothing restored, because the preset also wrote its other settings: inspect the masks before another write.",
    );
    expect(guardedParagraph).not.toMatch(/They [^.]*roll back to the previous masks on mismatch/);
  });
});
