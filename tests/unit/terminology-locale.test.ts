import { describe, expect, it } from "vitest";
import { localizeTerminology, normalizeTerminology } from "@/lib/tenant/terms";
import { createTranslator } from "@/lib/i18n/translator";
import en from "@/messages/en.json";
import fr from "@/messages/fr.json";
import de from "@/messages/de.json";

// UX-08: English preset terms stored once per org are shown in the UI language.
const stored = normalizeTerminology({ athlete: { one: "Player", other: "Players" }, program: { one: "Ballers", other: "Ballers" } });

describe("localizeTerminology", () => {
  it("translates preset words in French and German", () => {
    expect(localizeTerminology(stored, createTranslator("fr", fr as never, en as never)).athlete).toEqual({ one: "Joueur", other: "Joueurs" });
    expect(localizeTerminology(stored, createTranslator("de", de as never, en as never)).athlete).toEqual({ one: "Spieler", other: "Spieler" });
  });
  it("keeps a club's own word and leaves English untouched", () => {
    expect(localizeTerminology(stored, createTranslator("fr", fr as never, en as never)).program.other).toBe("Ballers");
    expect(localizeTerminology(stored, createTranslator("en", en as never)).athlete.other).toBe("Players");
  });
});
