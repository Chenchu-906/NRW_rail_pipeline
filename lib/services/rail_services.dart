import 'package:supabase_flutter/supabase_flutter.dart';

class StationOption {
  final String evaNo;
  final String name;

  const StationOption({
    required this.evaNo,
    required this.name,
  });
}

const List<StationOption> nrwStations = [
  StationOption(evaNo: '8000142', name: 'Hagen Hbf'),
  StationOption(evaNo: '8000080', name: 'Dortmund Hbf'),
  StationOption(evaNo: '8000266', name: 'Wuppertal Hbf'),
  StationOption(evaNo: '8000085', name: 'Düsseldorf Hbf'),
];

class TrainRisk {
  final String stopId;
  final String trainName;
  final String destination;
  final double predictedDelayMin;
  final double delayRiskProb;
  final String riskLevel;
  final DateTime? plannedDep;
  final DateTime? scoredAt;

  // Live Deutsche Bahn status from fact_train_stops
  final bool hasLiveStatus;
  final double liveDelayMin;
  final bool isCancelled;
  final String plannedPlatform;
  final String actualPlatform;

  const TrainRisk({
    required this.stopId,
    required this.trainName,
    required this.destination,
    required this.predictedDelayMin,
    required this.delayRiskProb,
    required this.riskLevel,
    required this.plannedDep,
    required this.scoredAt,
    required this.hasLiveStatus,
    required this.liveDelayMin,
    required this.isCancelled,
    required this.plannedPlatform,
    required this.actualPlatform,
  });

  DateTime? get estimatedDep {
    if (plannedDep == null) return null;
    return plannedDep!.add(Duration(minutes: predictedDelayMin.round()));
  }

  DateTime? get liveDep {
    if (plannedDep == null) return null;
    return plannedDep!.add(Duration(minutes: liveDelayMin.round()));
  }
  DateTime? get effectiveDep {
    if (plannedDep == null) return null;
    if (hasLiveStatus && !isCancelled && liveDelayMin > 0) {
      return liveDep;
    }
    return plannedDep;
  }

  bool get hasDeparted {
    final dep = effectiveDep;
    if (dep == null) return false;
    return dep.isBefore(DateTime.now());
  }

  bool get platformChanged =>
      plannedPlatform.isNotEmpty &&
          actualPlatform.isNotEmpty &&
          plannedPlatform != actualPlatform;

  String get displayPlatform {
    if (actualPlatform.isNotEmpty) return actualPlatform;
    return plannedPlatform;
  }

  /// True when DB still claims on-time, but ML predicts high disruption or >= 6m delay
  bool get isEarlyWarning =>
      hasLiveStatus &&
          !isCancelled &&
          liveDelayMin < 2 &&
          (riskLevel == 'HIGH' || predictedDelayMin >= 6);

  String get category {
    final upper = trainName.toUpperCase();
    if (upper.contains('ICE')) return 'ICE';
    if (upper.contains('FLX')) return 'FLX';
    if (upper.contains('IC')) return 'IC';
    if (upper.contains('RE')) return 'RE';
    if (upper.contains('RB')) return 'RB';
    if (upper.startsWith('S ') || upper.contains(' S')) return 'S';
    if (upper.contains('BUS')) return 'BUS';
    return trainName.split(' ').first;
  }

  factory TrainRisk.fromJoined(dynamic predRow, dynamic liveRow) {
    return TrainRisk(
      stopId: predRow['stop_id']?.toString() ?? '',
      trainName: predRow['train_name']?.toString() ?? 'Unknown',
      destination: predRow['destination']?.toString() ?? '',
      predictedDelayMin:
      ((predRow['predicted_delay_min'] ?? 0) as num).toDouble(),
      delayRiskProb: ((predRow['delay_risk_prob'] ?? 0) as num).toDouble(),
      riskLevel: (predRow['risk_level']?.toString() ?? 'LOW').toUpperCase(),
      plannedDep: DateTime.tryParse(predRow['planned_dep']?.toString() ?? ''),
      scoredAt: DateTime.tryParse(predRow['scored_at']?.toString() ?? ''),
      hasLiveStatus: liveRow != null,
      liveDelayMin: liveRow == null
          ? 0.0
          : ((liveRow['delay_min'] ?? 0) as num).toDouble(),
      isCancelled: liveRow != null && liveRow['is_cancelled'] == true,
      plannedPlatform: liveRow?['planned_platform']?.toString() ?? '',
      actualPlatform: liveRow?['actual_platform']?.toString() ?? '',
    );
  }
}

class LiveAlert {
  final String trainName;
  final String destination;
  final DateTime? plannedDep;
  final double delayMin;
  final bool isCancelled;
  final String plannedPlatform;
  final String actualPlatform;

  const LiveAlert({
    required this.trainName,
    required this.destination,
    required this.plannedDep,
    required this.delayMin,
    required this.isCancelled,
    required this.plannedPlatform,
    required this.actualPlatform,
  });

  bool get platformChanged =>
      plannedPlatform.isNotEmpty &&
          actualPlatform.isNotEmpty &&
          plannedPlatform != actualPlatform;

  factory LiveAlert.fromRow(dynamic row) {
    return LiveAlert(
      trainName: row['train_name']?.toString() ?? 'Unknown',
      destination: row['destination']?.toString() ?? '',
      plannedDep: DateTime.tryParse(row['planned_dep']?.toString() ?? ''),
      delayMin: ((row['delay_min'] ?? 0) as num).toDouble(),
      isCancelled: row['is_cancelled'] == true,
      plannedPlatform: row['planned_platform']?.toString() ?? '',
      actualPlatform: row['actual_platform']?.toString() ?? '',
    );
  }
}

class LineDelayStat {
  final String trainName;
  final int totalRuns;
  final double avgDelayMin;
  final double reliabilityPct;

  const LineDelayStat({
    required this.trainName,
    required this.totalRuns,
    required this.avgDelayMin,
    required this.reliabilityPct,
  });
}

class StationStats {
  final int totalStops;
  final double dbPunctualityPct;
  final double trueReliabilityPct;
  final double cancelRatePct;
  final double avgDelayMin;
  final List<LineDelayStat> worstLines;

  const StationStats({
    required this.totalStops,
    required this.dbPunctualityPct,
    required this.trueReliabilityPct,
    required this.cancelRatePct,
    required this.avgDelayMin,
    required this.worstLines,
  });
}

class RailService {
  final SupabaseClient _client = Supabase.instance.client;

  String _formatDbTimestamp(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  /// Tab 1: Upcoming ML forecasts merged with live DB status from fact_train_stops
  Future<List<TrainRisk>> fetchUpcomingRisks(
      String evaNo, {
        DateTime? fromTime,
      }) async {
    final start =
        fromTime ?? DateTime.now().subtract(const Duration(minutes: 15));
    final fromStr = _formatDbTimestamp(start);

    final List<dynamic> predRows = await _client
        .from('pred_train_risks')
        .select(
      'stop_id, train_name, destination, planned_dep, predicted_delay_min, delay_risk_prob, risk_level, scored_at',
    )
        .eq('eva_no', evaNo)
        .gte('planned_dep', fromStr)
        .order('planned_dep', ascending: true)
        .limit(80);

    final List<String> stopIds = [];
    for (final row in predRows) {
      final id = row['stop_id']?.toString() ?? '';
      if (id.isNotEmpty) stopIds.add(id);
    }

    List<dynamic> liveRows = [];
    if (stopIds.isNotEmpty) {
      liveRows = await _client
          .from('fact_train_stops')
          .select(
        'stop_id, delay_min, is_cancelled, planned_platform, actual_platform',
      )
          .inFilter('stop_id', stopIds);
    }

    final List<TrainRisk> results = [];
    for (final row in predRows) {
      final stopId = row['stop_id']?.toString() ?? '';
      dynamic matchedLive;
      for (final live in liveRows) {
        if (live['stop_id']?.toString() == stopId) {
          matchedLive = live;
          break;
        }
      }
      results.add(TrainRisk.fromJoined(row, matchedLive));
    }
    if (fromTime == null) {
      return results.where((t) => !t.hasDeparted).toList();
    }
    return results;
  }

  /// Tab 2: Recent cancellations, >= 6 min delays, and platform swaps
  Future<List<LiveAlert>> fetchRecentAlerts(String evaNo) async {
    final fromStr = _formatDbTimestamp(
      DateTime.now().subtract(const Duration(hours: 2)),
    );

    final List<dynamic> data = await _client
        .from('fact_train_stops')
        .select(
      'train_name, destination, planned_dep, delay_min, is_cancelled, planned_platform, actual_platform',
    )
        .eq('eva_no', evaNo)
        .gte('planned_dep', fromStr)
        .order('planned_dep', ascending: false)
        .limit(100);

    return data
        .map((row) => LiveAlert.fromRow(row))
        .where((a) => a.isCancelled || a.delayMin >= 6 || a.platformChanged)
        .toList();
  }

  /// Tab 3: Station KPIs computed from recent completed stops
  Future<StationStats> fetchStationStats(String evaNo) async {
    final nowStr = _formatDbTimestamp(DateTime.now());

    final List<dynamic> data = await _client
        .from('fact_train_stops')
        .select('train_name, delay_min, is_cancelled')
        .eq('eva_no', evaNo)
        .lte('planned_dep', nowStr)
        .order('planned_dep', ascending: false)
        .limit(250);

    if (data.isEmpty) {
      return const StationStats(
        totalStops: 0,
        dbPunctualityPct: 0,
        trueReliabilityPct: 0,
        cancelRatePct: 0,
        avgDelayMin: 0,
        worstLines: [],
      );
    }

    int cancelled = 0;
    int onTime = 0;
    int nonCancelled = 0;
    double delaySum = 0;

    final List<String> lineNames = [];
    final List<int> lineCounts = [];
    final List<int> lineOnTime = [];
    final List<double> lineDelaySum = [];

    for (final row in data) {
      final isCancelled = row['is_cancelled'] == true;
      final delay = ((row['delay_min'] ?? 0) as num).toDouble();
      final name = row['train_name']?.toString() ?? 'Unknown';

      if (isCancelled) {
        cancelled++;
      } else {
        nonCancelled++;
        delaySum += delay;
        if (delay < 6) onTime++;
      }

      final idx = lineNames.indexOf(name);
      if (idx == -1) {
        lineNames.add(name);
        lineCounts.add(1);
        lineOnTime.add((!isCancelled && delay < 6) ? 1 : 0);
        lineDelaySum.add(isCancelled ? 0 : delay);
      } else {
        lineCounts[idx]++;
        if (!isCancelled && delay < 6) lineOnTime[idx]++;
        if (!isCancelled) lineDelaySum[idx] += delay;
      }
    }

    final List<LineDelayStat> lines = [];
    for (int i = 0; i < lineNames.length; i++) {
      lines.add(
        LineDelayStat(
          trainName: lineNames[i],
          totalRuns: lineCounts[i],
          avgDelayMin: lineDelaySum[i] / lineCounts[i],
          reliabilityPct: (lineOnTime[i] / lineCounts[i]) * 100,
        ),
      );
    }

    lines.sort((a, b) => b.avgDelayMin.compareTo(a.avgDelayMin));

    return StationStats(
      totalStops: data.length,
      dbPunctualityPct: nonCancelled == 0 ? 0 : (onTime / nonCancelled) * 100,
      trueReliabilityPct: (onTime / data.length) * 100,
      cancelRatePct: (cancelled / data.length) * 100,
      avgDelayMin: nonCancelled == 0 ? 0 : delaySum / nonCancelled,
      worstLines: lines.take(6).toList(),
    );
  }
}