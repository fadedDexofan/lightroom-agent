import { isDeepStrictEqual } from "node:util";

function names(keywords) {
  if (isDeepStrictEqual(keywords, {})) return [];
  return Array.isArray(keywords) ? keywords.toSorted() : null;
}

async function availableKeyword(session, before) {
  const assigned = new Set(before.map((name) => name.toLowerCase()));
  const counts = new Map();
  const roots = [];
  let offset = 0;
  for (;;) {
    const { data } = await session.toolOrThrow("list_keywords", { offset });
    if (!data.keywords.length) break;
    for (const keyword of data.keywords) {
      const folded = keyword.name.toLowerCase();
      counts.set(folded, (counts.get(folded) ?? 0) + 1);
      if (!/[A-Z]/.test(keyword.name) || assigned.has(folded)) continue;
      if (keyword.path.includes("|")) return keyword;
      roots.push(keyword);
    }
    if (!data.has_more) break;
    offset += data.keywords.length;
  }
  return roots.find(({ name }) => counts.get(name.toLowerCase()) === 1);
}

export async function checkKeywords(session, master, report) {
  const data = async (name, args) => (await session.toolOrThrow(name, args)).data;
  const before = names((await session.photoMetadata(master)).keywords);
  const keyword = await availableKeyword(session, before);
  if (!keyword) {
    report.check("not exercised, no resolvable keyword with an ASCII capital absent from wide_plain", false, {
      master,
    });
    return;
  }
  const { path, name } = keyword;
  const { copies } = await data("create_virtual_copies", { photo_ids: [master], copy_name: "LRAGENT keywords" });
  const copy = copies[0].copy_photo_id;
  if (
    !report.check("created a distinct virtual copy", copy && copy !== master && copies[0].master_photo_id === master, {
      master,
      copy,
      keyword,
    })
  )
    return;
  const photo_ids = [copy];
  await data("set_keywords", { photo_ids, add_keywords: [path], create_missing: false });
  const read = async (label, expected) => {
    const { photo_id, keywords } = await session.photoMetadata(copy);
    return report.check(label, photo_id === copy && isDeepStrictEqual(names(keywords), expected), {
      copy,
      keywords,
      expected,
    });
  };
  if (!(await read("keyword assigned", [...before, name].sort()))) return;
  const lower = name.toLowerCase();
  await data("set_keywords", { photo_ids, remove_keywords: [lower] });
  if (!(await read(`removed "${lower}" by bare name`, before))) return;
  const { removed } = await data("remove_photos_from_catalog", { photo_ids, confirm: true });
  report.check("removed the copy", removed === 1, { copy, removed });
}
