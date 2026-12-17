import 'catalogue.dart';
import 'suggestions.dart';

/// Autopilot: DJ Assistant looks after the library by itself. On by
/// default. With it on:
/// - new music in library folders is noticed (folder watching) and scanned;
/// - every scan starts the Cloud Analysis crew (see autoprep.dart);
/// - the crew's findings are applied as "Apply confident fixes" unless the
///   DJ chose another mode on the Analyse page, and a title or artist that
///   is already filled is never replaced without review;
/// - safe offline fixes (file names, years in names, ...) fill empty fields;
/// - playlist links keep their crates up to date (playlists.dart).
/// Every automatic change can be undone one by one or all at once under
/// Changes ("Undo every automatic change").
bool autopilotOn(Catalogue cat) => (cat.getSetting('autopilot') ?? '1') == '1';

/// Offline suggestions fill an empty field at this confidence or more.
const autopilotFillAt = 0.5;

/// ... and replace an existing value only at this confidence or more (spelling
/// fixes from the rest of the library stay for review).
const autopilotReplaceAt = 0.9;

/// Fields Autopilot never replaces once they have a value (filling an empty
/// one is fine): a wrong guess here renames the song everywhere.
const protectedFields = {'title', 'artist'};

/// Runs the offline fixes: creates the local suggestions and accepts the
/// safe ones as automatic changes. Returns how many were applied.
int autopilotLocalFixes(Catalogue cat) {
  if (!autopilotOn(cat)) return 0;
  final s = SuggestionsService(cat)..generateLocal();
  return s.acceptRecommended(
    autopilotFillAt,
    autopilotReplaceAt,
    by: 'auto',
    protect: protectedFields,
  );
}
