/**
 * Catalog keys of the player messaging screens, in one place.
 *
 * Why a key map: scripts/i18n-client-keys.mjs skips every directory named
 * "messages" (meant for src/messages), so the /player/messages route files
 * are not scanned and the keys of the client components they render would
 * be missing from the player client catalog. This module is also imported
 * by messaging.tsx, which the player home renders, so the generator finds
 * these literals. Remove once the script only skips src/messages.
 */
export const MSG = {
  block: "playerPortal.messages.block",
  blockHint: "playerPortal.messages.blockHint",
  blocked: "playerPortal.messages.blocked",
  blockedNote: "playerPortal.messages.blockedNote",
  blockedShort: "playerPortal.messages.blockedShort",
  coachRole: "playerPortal.messages.coachRole",
  conversation: "playerPortal.messages.conversation",
  direct: "playerPortal.messages.direct",
  guardiansCopied: "playerPortal.messages.guardiansCopied",
  guardiansCopiedBeforeSend: "playerPortal.messages.guardiansCopiedBeforeSend",
  hidden: "playerPortal.messages.hidden",
  message: "playerPortal.messages.message",
  noMessagesYet: "playerPortal.messages.noMessagesYet",
  office: "playerPortal.messages.office",
  officeRole: "playerPortal.messages.officeRole",
  parentsCopiedShort: "playerPortal.messages.parentsCopiedShort",
  quietHours: "playerPortal.messages.quietHours",
  readOnly: "playerPortal.messages.readOnly",
  report: "playerPortal.messages.report",
  reportDefaultReason: "playerPortal.messages.reportDefaultReason",
  reportFrom: "playerPortal.messages.reportFrom",
  reportHint: "playerPortal.messages.reportHint",
  reportSend: "playerPortal.messages.reportSend",
  reportTitle: "playerPortal.messages.reportTitle",
  reported: "playerPortal.messages.reported",
  send: "playerPortal.messages.send",
  sideFamily: "playerPortal.messages.sideFamily",
  sideStaff: "playerPortal.messages.sideStaff",
  someone: "playerPortal.messages.someone",
  teamChannel: "playerPortal.messages.teamChannel",
  to: "playerPortal.messages.to",
  unblock: "playerPortal.messages.unblock",
  unblocked: "playerPortal.messages.unblocked",
  unreadCount: "playerPortal.messages.unreadCount",
  write: "playerPortal.messages.write",
} as const;
