/// Experimental narrow-projection alternative, NOT accepted for UI wiring.
/// Keeps legacy ordered money reducers and does not expose editable history.
library;

import '../../data/repositories/repositories.dart';
import 'archive_store.dart';
import 'orphan_groups.dart';
import 'patients_logic.dart';

class PatientCardPageData {
  const PatientCardPageData({
    required this.records,
    required this.prosthetics,
    required this.debts,
    required this.map,
  });
  final List<JMap> records, prosthetics, debts;
  final Map<String, PatientAgg> map;
}

PatientCardPageData readProjectedPatientPage(
  Repositories repos, {
  required List<String> names,
  PatientReadRepository? reader,
}) {
  final reads = reader ?? repos.patientReads;
  final sources = reads.readCardSources(names);
  final records = sources.records.cast<JMap>();
  final prosthetics = sources.prosthetics.cast<JMap>();
  final debts = sources.debts.cast<JMap>();
  final resolver = LazyIdentityResolver(
    records: (id) => reads.readCardParent('records', id),
    prosthetics: (id) => reads.readCardParent('prosthetics', id),
    debts: (id) => reads.readCardParent('debts', id),
  );
  final map = dropOrphanPatientGroups(
    buildPatientMap(
      records,
      prosthetics,
      debts,
      collectEntries: false,
      identityResolver: resolver,
    ),
    records: records,
    prosthetics: prosthetics,
    debts: debts,
    registeredNames: repos.patients.registeredAmong(names),
  );
  return PatientCardPageData(
    records: records,
    prosthetics: prosthetics,
    debts: debts,
    map: map,
  );
}

List<ClinicPatientRow> readProjectedPatientCards(
  Repositories repos, {
  required List<String> names,
  required Set<String> clinics,
  PatientReadRepository? reader,
}) {
  final page = readProjectedPatientPage(repos, names: names, reader: reader);
  final wanted = names.map((name) => name.trim()).toSet();
  final selectedClinics = clinics.isEmpty
      ? page.map.values.map((agg) => agg.clinic).toSet()
      : clinics;
  final archives = PatientArchiveStore(repos.settings).archivedKeys();
  return [
    for (final clinic in selectedClinics)
      ...clinicPatients(
        clinic,
        patientMap: page.map,
        records: page.records,
        prosthetics: page.prosthetics,
        debts: page.debts,
        archivedKeys: archives,
      ).where((row) => wanted.contains(row.agg.name)),
  ];
}
