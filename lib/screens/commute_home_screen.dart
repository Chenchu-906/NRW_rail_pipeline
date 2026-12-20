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
  DateTime? _customDepartureTime;
  int _currentTab = 0;
  String _selectedRiskFilter = 'ALL';
  bool _sortByRisk = false;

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
        return const Color(0xFF991B1B);
      case 'HIGH':
        return const Color(0xFFDC2626);
      case 'MEDIUM':
        return const Color(0xFFD97706);
      default:
        return const Color(0xFF15803D);
    }
  }

  Color _liveStatusColor(TrainRisk item) {
    if (item.isCancelled) return const Color(0xFF991B1B);
    if (!item.hasLiveStatus) return Colors.blueGrey;
    if (item.liveDelayMin >= 6) return const Color(0xFFDC2626);
    if (item.liveDelayMin >= 2) return const Color(0xFFD97706);
    return const Color(0xFF15803D);
  }

  String _liveStatusText(TrainRisk item) {
    if (item.isCancelled) return 'CANCELLED';
    if (!item.hasLiveStatus) return 'No feed';
    if (item.liveDelayMin < 1) return 'On time';
    return '+${item.liveDelayMin.round()}m (${_formatTime(item.liveDep)})';
  }

  Color _categoryColor(String cat) {
    switch (cat) {
      case 'ICE':
      case 'IC':
        return const Color(0xFFB91C1C);
      case 'FLX':
        return const Color(0xFF4D7C0F);
      case 'S':
        return const Color(0xFF0F766E);
      case 'RE':
      case 'RB':
        return const Color(0xFF1D4ED8);
      default:
        return const Color(0xFF475569);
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

  BoxDecoration _cardDecoration(BuildContext context, {Color? borderColor}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return BoxDecoration(
      color: isDark ? const Color(0xFF111827) : Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(
        color: borderColor ??
            (isDark
                ? Colors.white.withValues(alpha: 0.08)
                : const Color(0xFFE2E8F0)),
      ),
      boxShadow: isDark
          ? []
          : [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.04),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    );
  }

  Widget _buildHeroHeader(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        18,
        MediaQuery.of(context).padding.top + 12,
        18,
        16,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0F172A), Color(0xFF1E3A8A)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.train_rounded, color: Colors.white, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'NRW Rail Monitor',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        color: Color(0xFF4ADE80),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Proactive AI Risk • ${_stationNameFor(_selectedEvaNo)}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.8),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_currentTab != 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedEvaNo,
                  dropdownColor: const Color(0xFF1E293B),
                  iconEnabledColor: Colors.white,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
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
    );
  }

  void _showTrainDetails(TrainRisk item) {
    final badgeColor = item.isCancelled
        ? const Color(0xFF991B1B)
        : _riskColor(item.riskLevel);
    final liveColor = _liveStatusColor(item);

    String advice = 'Normal operations expected. Standard buffer is fine.';
    if (item.isCancelled) {
      advice =
      'This train is marked CANCELLED in Deutsche Bahn live data. Look for an alternative connection immediately.';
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
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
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
                '${_stationNameFor(_selectedEvaNo)} → ${item.destination}',
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (item.displayPlatform.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  item.platformChanged
                      ? 'Platform swap: Gl. ${item.plannedPlatform} → Gl. ${item.actualPlatform}'
                      : 'Platform: Gl. ${item.displayPlatform}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: item.platformChanged
                        ? Colors.purple.shade600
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
                      const Color(0xFF1E3A8A),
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
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: badgeColor.withValues(alpha: 0.25)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.auto_awesome, color: badgeColor, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        advice,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          color: badgeColor,
                          fontWeight: FontWeight.w500,
                        ),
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
      padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 6),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.18)),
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

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      padding: const EdgeInsets.all(14),
      decoration: _cardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Route timeline graphic (origin dot -> line -> destination pin)
              Column(
                children: [
                  Container(
                    width: 11,
                    height: 11,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1D4ED8),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFF93C5FD),
                        width: 2.5,
                      ),
                    ),
                  ),
                  Container(
                    width: 2,
                    height: 30,
                    margin: const EdgeInsets.symmetric(vertical: 3),
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                  const Icon(
                    Icons.place_rounded,
                    size: 16,
                    color: Color(0xFFDC2626),
                  ),
                ],
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _selectedEvaNo,
                          isExpanded: true,
                          isDense: true,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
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
                    const SizedBox(height: 8),
                    TextField(
                      controller: _destController,
                      onChanged: (val) =>
                          setState(() => _destinationQuery = val),
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'Destination or train (e.g. Köln, RE13)',
                        filled: true,
                        fillColor: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: 0.45),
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
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: 'Swap From & To',
                onPressed: _swapStations,
                icon: const Icon(Icons.swap_vert_rounded),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: _pickDepartureTime,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E3A8A).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.schedule_rounded,
                        size: 15,
                        color: Color(0xFF1E3A8A),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _customDepartureTime == null
                            ? 'Depart: Now'
                            : 'Depart: ${_formatTime(_customDepartureTime)}+',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF1E3A8A),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_customDepartureTime != null) ...[
                const SizedBox(width: 6),
                InkWell(
                  onTap: _resetDepartureTime,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Text(
                      'Reset',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFDC2626),
                      ),
                    ),
                  ),
                ),
              ],
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => setState(() => _sortByRisk = !_sortByRisk),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest
                        .withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.sort_rounded, size: 15),
                      const SizedBox(width: 5),
                      Text(
                        _sortByRisk ? 'Sort: Risk' : 'Sort: Soonest',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (quickDests.isNotEmpty) ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final dest in quickDests)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () {
                          _destController.text = dest;
                          setState(() => _destinationQuery = dest);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: Theme.of(context)
                                  .colorScheme
                                  .outlineVariant,
                            ),
                          ),
                          child: Text(
                            dest,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryStrip(List<TrainRisk> items) {
    final highCount = items.where((e) => e.riskLevel == 'HIGH').length;
    final medCount = items.where((e) => e.riskLevel == 'MEDIUM').length;
    final lowCount = items.where((e) => e.riskLevel == 'LOW').length;
    final earlyWarnings = items.where((e) => e.isEarlyWarning).length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: _kpiTile('HIGH', '$highCount', const Color(0xFFDC2626)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _kpiTile('MED', '$medCount', const Color(0xFFD97706)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _kpiTile('LOW', '$lowCount', const Color(0xFF15803D)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _kpiTile(
              'EARLY WARN',
              '$earlyWarnings',
              const Color(0xFF6D28D9),
            ),
          ),
        ],
      ),
    );
  }

  Widget _kpiTile(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
      decoration: _cardDecoration(
        context,
        borderColor: color.withValues(alpha: 0.25),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: color.withValues(alpha: 0.85),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDepartureCard(TrainRisk item) {
    final badgeColor = item.isCancelled
        ? const Color(0xFF991B1B)
        : _riskColor(item.riskLevel);
    final liveColor = _liveStatusColor(item);
    final catColor = _categoryColor(item.category);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: _cardDecoration(context),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showTrainDetails(item),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Left colored risk strip
              Container(width: 4.5, color: badgeColor),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Scheduled time + countdown + platform pill
                          SizedBox(
                            width: 66,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _formatTime(item.plannedDep),
                                  style: TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.5,
                                    decoration: item.isCancelled
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                                ),
                                Text(
                                  _formatCountdown(item.plannedDep),
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                                if (item.displayPlatform.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: item.platformChanged
                                          ? Colors.purple.withValues(alpha: 0.12)
                                          : Theme.of(context)
                                          .colorScheme
                                          .surfaceContainerHighest
                                          .withValues(alpha: 0.6),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      item.platformChanged
                                          ? 'Gl.${item.plannedPlatform}→${item.actualPlatform}'
                                          : 'Gl. ${item.displayPlatform}',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: item.platformChanged
                                            ? Colors.purple.shade700
                                            : Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          // Train badge, name & destination
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: catColor,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        item.category,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w800,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        item.trainName,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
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
                          // Risk badge + Early Warning pill
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: badgeColor,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  item.isCancelled
                                      ? 'CANCELLED'
                                      : '${(item.delayRiskProb * 100).round()}% ${item.riskLevel}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 10.5,
                                  ),
                                ),
                              ),
                              if (item.isEarlyWarning) ...[
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF6D28D9)
                                        .withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text(
                                    'EARLY WARN',
                                    style: TextStyle(
                                      color: Color(0xFF6D28D9),
                                      fontWeight: FontWeight.w800,
                                      fontSize: 9,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      // DB Live vs. AI Forecast comparison strip
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest
                              .withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.sensors_rounded,
                                    size: 13,
                                    color: liveColor,
                                  ),
                                  const SizedBox(width: 4),
                                  const Text(
                                    'DB: ',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Flexible(
                                    child: Text(
                                      _liveStatusText(item),
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: liveColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              width: 1,
                              height: 14,
                              margin: const EdgeInsets.symmetric(horizontal: 8),
                              color:
                              Theme.of(context).colorScheme.outlineVariant,
                            ),
                            Row(
                              children: [
                                Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 13,
                                  color: _riskColor(item.riskLevel),
                                ),
                                const SizedBox(width: 4),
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
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: _riskColor(item.riskLevel),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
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

          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _buildJourneyCard(allItems)),
              SliverToBoxAdapter(child: _buildSummaryStrip(filtered)),
              SliverToBoxAdapter(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                  child: Row(
                    children: [
                      for (final level in ['ALL', 'HIGH', 'MEDIUM', 'LOW'])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              level,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            selected: _selectedRiskFilter == level,
                            onSelected: (_) {
                              setState(() => _selectedRiskFilter = level);
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (filtered.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(
                        q.isEmpty
                            ? 'No upcoming departures found for ${_stationNameFor(_selectedEvaNo)}.'
                            : 'No upcoming trains from ${_stationNameFor(_selectedEvaNo)} matching "$_destinationQuery".',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                          (context, index) => _buildDepartureCard(filtered[index]),
                      childCount: filtered.length,
                    ),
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
              padding: const EdgeInsets.all(32),
              children: [
                Icon(
                  Icons.check_circle_outline_rounded,
                  size: 48,
                  color: Colors.green.shade600,
                ),
                const SizedBox(height: 12),
                Text(
                  'All clear at ${_stationNameFor(_selectedEvaNo)}.\nNo cancellations, ≥6 min delays, or platform swaps in the last 2 hours.',
                  textAlign: TextAlign.center,
                ),
              ],
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
            itemCount: alerts.length,
            itemBuilder: (context, index) {
              final alert = alerts[index];
              final isCancel = alert.isCancelled;
              final accent = isCancel
                  ? const Color(0xFF991B1B)
                  : alert.platformChanged
                  ? const Color(0xFF7E22CE)
                  : const Color(0xFFD97706);

              String statusLabel = '+${alert.delayMin.round()} min';
              if (isCancel) {
                statusLabel = 'CANCELLED';
              } else if (alert.platformChanged) {
                statusLabel =
                'Gl. ${alert.plannedPlatform} → ${alert.actualPlatform}';
              }

              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: _cardDecoration(context),
                clipBehavior: Clip.antiAlias,
                child: IntrinsicHeight(
                  child: Row(
                    children: [
                      Container(width: 4.5, color: accent),
                      Expanded(
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: accent.withValues(alpha: 0.14),
                            child: Icon(
                              isCancel
                                  ? Icons.cancel_rounded
                                  : alert.platformChanged
                                  ? Icons.compare_arrows_rounded
                                  : Icons.schedule_rounded,
                              color: accent,
                              size: 20,
                            ),
                          ),
                          title: Text(
                            '${_formatTime(alert.plannedDep)} • ${alert.trainName}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                            ),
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
                                fontWeight: FontWeight.w800,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildReliabilityBar(String label, double pct, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
            Text(
              '${pct.toStringAsFixed(1)}%',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: (pct / 100).clamp(0.0, 1.0),
            minHeight: 8,
            backgroundColor: color.withValues(alpha: 0.14),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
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
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
            children: [
              // Reliability Scorecard
              Container(
                padding: const EdgeInsets.all(16),
                decoration: _cardDecoration(context),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_stationNameFor(_selectedEvaNo)} Scorecard',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      'Based on last ${stats.totalStops} completed departures',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _buildReliabilityBar(
                      'Official DB Punctuality (excl. cancellations)',
                      stats.dbPunctualityPct,
                      const Color(0xFF1D4ED8),
                    ),
                    const SizedBox(height: 12),
                    _buildReliabilityBar(
                      'True Commuter Reliability (incl. cancellations)',
                      stats.trueReliabilityPct,
                      const Color(0xFF0F766E),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _kpiTile(
                      'CANCELLATION RATE',
                      '${stats.cancelRatePct.toStringAsFixed(1)}%',
                      const Color(0xFFDC2626),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _kpiTile(
                      'AVERAGE DELAY',
                      '+${stats.avgDelayMin.toStringAsFixed(1)} min',
                      const Color(0xFFD97706),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const Padding(
                padding: EdgeInsets.only(left: 4, bottom: 8),
                child: Text(
                  'Most Delayed Lines',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
              ),
              for (final line in stats.worstLines)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: _cardDecoration(context),
                  child: ListTile(
                    title: Text(
                      line.trainName,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      '${line.totalRuns} stops • ${line.reliabilityPct.toStringAsFixed(0)}% on-time',
                    ),
                    trailing: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: (line.avgDelayMin >= 6
                            ? const Color(0xFFDC2626)
                            : const Color(0xFFD97706))
                            .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '+${line.avgDelayMin.toStringAsFixed(1)} min',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                          color: line.avgDelayMin >= 6
                              ? const Color(0xFFDC2626)
                              : const Color(0xFFD97706),
                        ),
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
      body: Column(
        children: [
          _buildHeroHeader(context),
          Expanded(child: pages[_currentTab]),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentTab,
        onDestinationSelected: (idx) => setState(() => _currentTab = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.train_outlined),
            selectedIcon: Icon(Icons.train_rounded),
            label: 'Departures',
          ),
          NavigationDestination(
            icon: Icon(Icons.warning_amber_outlined),
            selectedIcon: Icon(Icons.warning_amber_rounded),
            label: 'Alerts',
          ),
          NavigationDestination(
            icon: Icon(Icons.analytics_outlined),
            selectedIcon: Icon(Icons.analytics_rounded),
            label: 'Stats',
          ),
        ],
      ),
    );
  }
}