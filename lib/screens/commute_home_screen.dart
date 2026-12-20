import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/rail_services.dart';

class CommuteHomeScreen extends StatefulWidget {
  const CommuteHomeScreen({super.key});

  @override
  State<CommuteHomeScreen> createState() => _CommuteHomeScreenState();
}

class _CommuteHomeScreenState extends State<CommuteHomeScreen> {
  final _railService = RailService();
  final _destController = TextEditingController();
  static const _stationKey = 'selected_eva_no';

  String _selectedEvaNo = nrwStations.first.evaNo;
  String _destinationQuery = '';
  DateTime? _customDepartureTime; // null = "Now"
  int _currentTab = 0;
  String _selectedRiskFilter = 'ALL'; // ALL, HIGH, MEDIUM, LOW
  bool _sortByRisk = false; // false = Soonest first, true = Highest risk first

  Future<List<TrainRisk>>? _risksFuture;
  Future<List<LiveAlert>>? _alertsFuture;
  Future<StationStats>? _statsFuture;

  @override
  void initState() {
    super.initState();
    _loadSavedStation();
  }

  @override
  void dispose() {
    _destController.dispose();
    super.dispose();
  }

  String _stationNameFor(String evaNo) {
    for (final s in nrwStations) {
      if (s.evaNo == evaNo) return s.name;
    }
    return nrwStations.first.name;
  }

  void _reloadAll() {
    _risksFuture = _railService.fetchUpcomingRisks(
      _selectedEvaNo,
      fromTime: _customDepartureTime,
    );
    _alertsFuture = _railService.fetchRecentAlerts(_selectedEvaNo);
    _statsFuture = _railService.fetchStationStats(_selectedEvaNo);
  }

  Future<void> _loadSavedStation() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_stationKey) ?? nrwStations.first.evaNo;
    final isValid = nrwStations.any((s) => s.evaNo == saved);

    setState(() {
      _selectedEvaNo = isValid ? saved : nrwStations.first.evaNo;
      _reloadAll();
    });
  }

  Future<void> _onStationChanged(String? evaNo) async {
    if (evaNo == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_stationKey, evaNo);
    setState(() {
      _selectedEvaNo = evaNo;
      _reloadAll();
    });
  }

  Future<void> _pickDepartureTime() async {
    final now = DateTime.now();
    final initial = _customDepartureTime != null
        ? TimeOfDay.fromDateTime(_customDepartureTime!)
        : TimeOfDay.fromDateTime(now);

    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
    );
    if (picked == null) return;

    final chosen = DateTime(
      now.year,
      now.month,
      now.day,
      picked.hour,
      picked.minute,
    );

    setState(() {
      _customDepartureTime = chosen;
      _risksFuture = _railService.fetchUpcomingRisks(
        _selectedEvaNo,
        fromTime: _customDepartureTime,
      );
    });
  }

  void _resetDepartureTime() {
    setState(() {
      _customDepartureTime = null;
      _risksFuture = _railService.fetchUpcomingRisks(_selectedEvaNo);
    });
  }

  Future<void> _swapStations() async {
    final q = _destinationQuery.trim().toLowerCase();
    if (q.isEmpty) return;

    StationOption? matchedHub;
    for (final s in nrwStations) {
      if (s.name.toLowerCase().contains(q) ||
          q.contains(s.name.split(' ').first.toLowerCase())) {
        matchedHub = s;
        break;
      }
    }

    if (matchedHub == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Swap works between tracked NRW hubs (Hagen, Dortmund, Wuppertal, Düsseldorf).',
          ),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    final oldFromName = _stationNameFor(_selectedEvaNo);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_stationKey, matchedHub.evaNo);

    setState(() {
      _selectedEvaNo = matchedHub!.evaNo;
      _destinationQuery = oldFromName;
      _destController.text = oldFromName;
      _reloadAll();
    });
  }

  Future<void> _refreshCurrent() async {
    setState(() {
      _reloadAll();
    });
    if (_currentTab == 0) await _risksFuture;
    if (_currentTab == 1) await _alertsFuture;
    if (_currentTab == 2) await _statsFuture;
  }

  Color _riskColor(String level) {
    switch (level.toUpperCase()) {
      case 'CANCELLED':
        return Colors.red.shade900;
      case 'HIGH':
        return Colors.red.shade600;
      case 'MEDIUM':
        return Colors.orange.shade700;
      default:
        return Colors.green.shade700;
    }
  }

  Color _liveStatusColor(TrainRisk item) {
    if (item.isCancelled) return Colors.red.shade900;
    if (!item.hasLiveStatus) return Colors.blueGrey.shade600;
    if (item.liveDelayMin >= 6) return Colors.red.shade600;
    if (item.liveDelayMin >= 2) return Colors.orange.shade700;
    return Colors.green.shade700;
  }

  String _liveStatusText(TrainRisk item) {
    if (item.isCancelled) return 'CANCELLED';
    if (!item.hasLiveStatus) return 'No live feed';
    if (item.liveDelayMin < 1) return 'On time';
    return '+${item.liveDelayMin.round()} min (${_formatTime(item.liveDep)})';
  }

  Color _categoryColor(String cat) {
    switch (cat) {
      case 'ICE':
      case 'IC':
        return Colors.red.shade700;
      case 'FLX':
        return Colors.lightGreen.shade700;
      case 'S':
        return Colors.teal.shade700;
      case 'RE':
      case 'RB':
        return Colors.indigo.shade600;
      default:
        return Colors.blueGrey.shade600;
    }
  }

  String _formatTime(DateTime? dt) {
    if (dt == null) return '--:--';
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _formatCountdown(DateTime? dt) {
    if (dt == null) return '';
    final diff = dt.difference(DateTime.now()).inMinutes;
    if (diff < -1) return '${diff.abs()}m ago';
    if (diff <= 0) return 'now';
    if (diff < 60) return 'in $diff min';
    final hrs = diff ~/ 60;
    final mins = diff % 60;
    return 'in ${hrs}h ${mins}m';
  }

  void _showTrainDetails(TrainRisk item) {
    final badgeColor = item.isCancelled
        ? Colors.red.shade900
        : _riskColor(item.riskLevel);
    final liveColor = _liveStatusColor(item);

    String advice = 'Normal operations expected. Standard buffer is fine.';
    if (item.isCancelled) {
      advice = 'This train is marked CANCELLED in Deutsche Bahn live data. Look for an alternative connection immediately.';
    } else if (item.isEarlyWarning) {
      advice =
      'Early Warning: DB currently reports this train on time, but our model detects high disruption risk from live corridor congestion. Plan an earlier backup.';
    } else if (item.riskLevel == 'HIGH') {
      advice =
      'High disruption risk. Consider an earlier train or check DB Navigator for platform/route changes.';
    } else if (item.riskLevel == 'MEDIUM') {
      advice =
      'Moderate delay risk. Allow extra transfer buffer at connecting hubs.';
    }

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: _categoryColor(item.category),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      item.category,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      item.trainName,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: badgeColor,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      item.isCancelled ? 'CANCELLED' : item.riskLevel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'From ${_stationNameFor(_selectedEvaNo)} → ${item.destination}',
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (item.displayPlatform.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  item.platformChanged
                      ? 'Platform changed: Gl. ${item.plannedPlatform} → Gl. ${item.actualPlatform}'
                      : 'Platform: Gl. ${item.displayPlatform}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: item.platformChanged
                        ? Colors.purple.shade700
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: _detailMetric(
                      'Scheduled',
                      _formatTime(item.plannedDep),
                      Colors.indigo,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _detailMetric(
                      'DB Live',
                      item.isCancelled
                          ? 'CANCEL'
                          : !item.hasLiveStatus
                          ? '--'
                          : item.liveDelayMin < 1
                          ? 'On time'
                          : '+${item.liveDelayMin.round()}m',
                      liveColor,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _detailMetric(
                      'AI Forecast',
                      '${_formatTime(item.estimatedDep)} (+${item.predictedDelayMin.toStringAsFixed(0)}m)',
                      _riskColor(item.riskLevel),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline, color: badgeColor, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        advice,
                        style: TextStyle(fontSize: 13, color: badgeColor),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'AI disruption risk: ${(item.delayRiskProb * 100).round()}% • Scored at ${_formatTime(item.scoredAt)} UTC',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _detailMetric(String label, String value, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: accent,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildJourneyCard(List<TrainRisk> allItems) {
    final List<String> quickDests = [];
    for (final item in allItems) {
      if (item.destination.isNotEmpty &&
          !quickDests.contains(item.destination)) {
        quickDests.add(item.destination);
      }
      if (quickDests.length >= 6) break;
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Theme.of(context).colorScheme.outlineVariant,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.my_location,
                              size: 18,
                              color: Colors.indigo,
                            ),
                            const SizedBox(width: 8),
                            const Text(
                              'From:',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  value: _selectedEvaNo,
                                  isExpanded: true,
                                  isDense: true,
                                  items: nrwStations
                                      .map(
                                        (s) => DropdownMenuItem<String>(
                                      value: s.evaNo,
                                      child: Text(
                                        s.name,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  )
                                      .toList(),
                                  onChanged: _onStationChanged,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _destController,
                        onChanged: (val) =>
                            setState(() => _destinationQuery = val),
                        decoration: InputDecoration(
                          hintText: 'To: Destination or train (e.g. Köln, RE13)',
                          prefixIcon: const Icon(
                            Icons.place_outlined,
                            size: 19,
                            color: Colors.redAccent,
                          ),
                          suffixIcon: _destinationQuery.isEmpty
                              ? null
                              : IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _destController.clear();
                              setState(() => _destinationQuery = '');
                            },
                          ),
                          isDense: true,
                          contentPadding:
                          const EdgeInsets.symmetric(vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filledTonal(
                  tooltip: 'Swap From & To',
                  onPressed: _swapStations,
                  icon: const Icon(Icons.swap_vert),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                ActionChip(
                  avatar: const Icon(Icons.schedule, size: 16),
                  label: Text(
                    _customDepartureTime == null
                        ? 'Depart: Now'
                        : 'Depart: ${_formatTime(_customDepartureTime)}+',
                  ),
                  onPressed: _pickDepartureTime,
                ),
                if (_customDepartureTime != null) ...[
                  const SizedBox(width: 6),
                  TextButton(
                    onPressed: _resetDepartureTime,
                    child: const Text('Reset to Now'),
                  ),
                ],
                const Spacer(),
                ActionChip(
                  avatar: const Icon(Icons.sort, size: 16),
                  label: Text(_sortByRisk ? 'Risk' : 'Soonest'),
                  onPressed: () {
                    setState(() => _sortByRisk = !_sortByRisk);
                  },
                ),
              ],
            ),
            if (quickDests.isNotEmpty) ...[
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final dest in quickDests)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            dest,
                            style: const TextStyle(fontSize: 11),
                          ),
                          onPressed: () {
                            _destController.text = dest;
                            setState(() => _destinationQuery = dest);
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryStrip(List<TrainRisk> items) {
    final highCount = items.where((e) => e.riskLevel == 'HIGH').length;
    final medCount = items.where((e) => e.riskLevel == 'MEDIUM').length;
    final lowCount = items.where((e) => e.riskLevel == 'LOW').length;
    final earlyWarnings = items.where((e) => e.isEarlyWarning).length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
      child: Row(
        children: [
          Expanded(child: _kpiTile('HIGH', '$highCount', Colors.red.shade600)),
          const SizedBox(width: 8),
          Expanded(
            child: _kpiTile('MEDIUM', '$medCount', Colors.orange.shade700),
          ),
          const SizedBox(width: 8),
          Expanded(child: _kpiTile('LOW', '$lowCount', Colors.green.shade700)),
          const SizedBox(width: 8),
          Expanded(
            child: _kpiTile(
              'EARLY WARN',
              '$earlyWarnings',
              Colors.deepPurple.shade600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _kpiTile(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeparturesTab() {
    if (_risksFuture == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return RefreshIndicator(
      onRefresh: _refreshCurrent,
      child: FutureBuilder<List<TrainRisk>>(
        future: _risksFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: [Text('Error loading forecasts: ${snapshot.error}')],
            );
          }

          final allItems = snapshot.data ?? [];
          final q = _destinationQuery.trim().toLowerCase();

          final filtered = allItems.where((item) {
            final matchesRisk = _selectedRiskFilter == 'ALL' ||
                item.riskLevel == _selectedRiskFilter;
            final matchesDest = q.isEmpty ||
                item.destination.toLowerCase().contains(q) ||
                item.trainName.toLowerCase().contains(q);
            return matchesRisk && matchesDest;
          }).toList();

          if (_sortByRisk) {
            filtered.sort((a, b) => b.delayRiskProb.compareTo(a.delayRiskProb));
          } else {
            filtered.sort((a, b) {
              final at = a.plannedDep ?? DateTime(2099);
              final bt = b.plannedDep ?? DateTime(2099);
              return at.compareTo(bt);
            });
          }

          return Column(
            children: [
              _buildJourneyCard(allItems),
              _buildSummaryStrip(filtered),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Row(
                  children: [
                    for (final level in ['ALL', 'HIGH', 'MEDIUM', 'LOW'])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(level),
                          selected: _selectedRiskFilter == level,
                          onSelected: (_) {
                            setState(() => _selectedRiskFilter = level);
                          },
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Center(
                      child: Text(
                        q.isEmpty
                            ? 'No upcoming departures found for ${_stationNameFor(_selectedEvaNo)}.'
                            : 'No upcoming trains from ${_stationNameFor(_selectedEvaNo)} matching "$_destinationQuery".',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                )
                    : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final item = filtered[index];
                    final badgeColor = item.isCancelled
                        ? Colors.red.shade900
                        : _riskColor(item.riskLevel);
                    final liveColor = _liveStatusColor(item);
                    final catColor = _categoryColor(item.category);

                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _showTrainDetails(item),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment:
                                CrossAxisAlignment.start,
                                children: [
                                  // Scheduled time + countdown + platform
                                  SizedBox(
                                    width: 64,
                                    child: Column(
                                      crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _formatTime(item.plannedDep),
                                          style: TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold,
                                            decoration: item.isCancelled
                                                ? TextDecoration
                                                .lineThrough
                                                : null,
                                          ),
                                        ),
                                        Text(
                                          _formatCountdown(
                                            item.plannedDep,
                                          ),
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                        if (item.displayPlatform
                                            .isNotEmpty) ...[
                                          const SizedBox(height: 3),
                                          Text(
                                            item.platformChanged
                                                ? 'Gl. ${item.plannedPlatform}→${item.actualPlatform}'
                                                : 'Gl. ${item.displayPlatform}',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                              color: item.platformChanged
                                                  ? Colors.purple.shade700
                                                  : Colors
                                                  .blueGrey.shade700,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  // Train name + destination
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Container(
                                              padding: const EdgeInsets
                                                  .symmetric(
                                                horizontal: 6,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: catColor,
                                                borderRadius:
                                                BorderRadius.circular(
                                                  6,
                                                ),
                                              ),
                                              child: Text(
                                                item.category,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontWeight:
                                                  FontWeight.bold,
                                                  fontSize: 10,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Expanded(
                                              child: Text(
                                                item.trainName,
                                                overflow:
                                                TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontWeight:
                                                  FontWeight.bold,
                                                  fontSize: 15,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          item.destination.isEmpty
                                              ? 'Unknown destination'
                                              : '→ ${item.destination}',
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  // Risk badge
                                  Column(
                                    crossAxisAlignment:
                                    CrossAxisAlignment.end,
                                    children: [
                                      Container(
                                        padding:
                                        const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: badgeColor,
                                          borderRadius:
                                          BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          item.isCancelled
                                              ? 'CANCELLED'
                                              : '${(item.delayRiskProb * 100).round()}% ${item.riskLevel}',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                      if (item.isEarlyWarning) ...[
                                        const SizedBox(height: 4),
                                        Container(
                                          padding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors
                                                .deepPurple.shade50,
                                            borderRadius:
                                            BorderRadius.circular(6),
                                            border: Border.all(
                                              color: Colors
                                                  .deepPurple.shade300,
                                            ),
                                          ),
                                          child: Text(
                                            'EARLY WARNING',
                                            style: TextStyle(
                                              color: Colors
                                                  .deepPurple.shade700,
                                              fontWeight: FontWeight.bold,
                                              fontSize: 9,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              // DB Live vs. AI Forecast comparison bar
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Row(
                                        children: [
                                          const Text(
                                            'DB Live: ',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Flexible(
                                            child: Text(
                                              _liveStatusText(item),
                                              overflow:
                                              TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight:
                                                FontWeight.bold,
                                                color: liveColor,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Row(
                                      children: [
                                        const Text(
                                          'AI: ',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        Text(
                                          '${_formatTime(item.estimatedDep)} (+${item.predictedDelayMin.toStringAsFixed(1)}m)',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: _riskColor(
                                              item.riskLevel,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 8),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: item.isCancelled
                                      ? 1.0
                                      : item.delayRiskProb
                                      .clamp(0.0, 1.0),
                                  minHeight: 4,
                                  backgroundColor:
                                  badgeColor.withValues(alpha: 0.15),
                                  valueColor:
                                  AlwaysStoppedAnimation<Color>(
                                    badgeColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildAlertsTab() {
    if (_alertsFuture == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return RefreshIndicator(
      onRefresh: _refreshCurrent,
      child: FutureBuilder<List<LiveAlert>>(
        future: _alertsFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: [Text('Error loading alerts: ${snapshot.error}')],
            );
          }

          final alerts = snapshot.data ?? [];
          if (alerts.isEmpty) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Center(
                  child: Text(
                    'No recent cancellations, ≥6 min delays, or platform swaps at ${_stationNameFor(_selectedEvaNo)}.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: alerts.length,
            itemBuilder: (context, index) {
              final alert = alerts[index];
              final isCancel = alert.isCancelled;
              final accent = isCancel
                  ? Colors.red.shade900
                  : alert.platformChanged
                  ? Colors.purple.shade700
                  : Colors.orange.shade800;

              String statusLabel = '+${alert.delayMin.round()} min delay';
              if (isCancel) {
                statusLabel = 'CANCELLED';
              } else if (alert.platformChanged) {
                statusLabel =
                'Gl. ${alert.plannedPlatform} → ${alert.actualPlatform}';
              }

              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: accent.withValues(alpha: 0.15),
                    child: Icon(
                      isCancel
                          ? Icons.cancel_outlined
                          : alert.platformChanged
                          ? Icons.compare_arrows
                          : Icons.schedule,
                      color: accent,
                    ),
                  ),
                  title: Text(
                    '${_formatTime(alert.plannedDep)} • ${alert.trainName}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    alert.destination.isEmpty
                        ? 'Platform ${alert.actualPlatform}'
                        : '→ ${alert.destination}',
                  ),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      statusLabel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildStatsTab() {
    if (_statsFuture == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return RefreshIndicator(
      onRefresh: _refreshCurrent,
      child: FutureBuilder<StationStats>(
        future: _statsFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: [Text('Error loading stats: ${snapshot.error}')],
            );
          }

          final stats = snapshot.data;
          if (stats == null || stats.totalStops == 0) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: const [Text('Not enough recent stop data yet.')],
            );
          }

          return ListView(
            padding: const EdgeInsets.all(14),
            children: [
              Text(
                '${_stationNameFor(_selectedEvaNo)} • Last ${stats.totalStops} Departures',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _kpiTile(
                      'DB PUNCTUALITY',
                      '${stats.dbPunctualityPct.toStringAsFixed(1)}%',
                      Colors.indigo.shade600,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _kpiTile(
                      'TRUE RELIABILITY',
                      '${stats.trueReliabilityPct.toStringAsFixed(1)}%',
                      Colors.teal.shade700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _kpiTile(
                      'CANCELLED',
                      '${stats.cancelRatePct.toStringAsFixed(1)}%',
                      Colors.red.shade700,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _kpiTile(
                      'AVG DELAY',
                      '+${stats.avgDelayMin.toStringAsFixed(1)}m',
                      Colors.orange.shade800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              const Text(
                'Most Delayed Lines',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              for (final line in stats.worstLines)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: Text(
                      line.trainName,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      '${line.totalRuns} stops • ${line.reliabilityPct.toStringAsFixed(0)}% on-time',
                    ),
                    trailing: Text(
                      '+${line.avgDelayMin.toStringAsFixed(1)} min',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: line.avgDelayMin >= 6
                            ? Colors.red.shade600
                            : Colors.orange.shade700,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _buildDeparturesTab(),
      _buildAlertsTab(),
      _buildStatsTab(),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('NRW Rail Monitor'),
        actions: [
          if (_currentTab != 0)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedEvaNo,
                  dropdownColor: Theme.of(context).colorScheme.surfaceContainer,
                  items: nrwStations
                      .map(
                        (s) => DropdownMenuItem<String>(
                      value: s.evaNo,
                      child: Text(s.name),
                    ),
                  )
                      .toList(),
                  onChanged: _onStationChanged,
                ),
              ),
            ),
        ],
      ),
      body: pages[_currentTab],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentTab,
        onDestinationSelected: (idx) => setState(() => _currentTab = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.train_outlined),
            selectedIcon: Icon(Icons.train),
            label: 'Departures',
          ),
          NavigationDestination(
            icon: Icon(Icons.warning_amber_outlined),
            selectedIcon: Icon(Icons.warning_amber_rounded),
            label: 'Alerts',
          ),
          NavigationDestination(
            icon: Icon(Icons.analytics_outlined),
            selectedIcon: Icon(Icons.analytics),
            label: 'Stats',
          ),
        ],
      ),
    );
  }
}