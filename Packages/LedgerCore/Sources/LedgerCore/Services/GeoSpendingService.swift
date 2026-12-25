import Foundation
import GRDB

public struct GeoSpendingPoint: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let amountMinor: Int64
    public let occurredAtMs: Int64
    public let merchant: String?
    public let note: String?
    public let latitude: Double
    public let longitude: Double
    public let placeName: String
    public let districtName: String?

    public init(
        id: UUID,
        amountMinor: Int64,
        occurredAtMs: Int64,
        merchant: String?,
        note: String?,
        latitude: Double,
        longitude: Double,
        placeName: String,
        districtName: String?
    ) {
        self.id = id
        self.amountMinor = amountMinor
        self.occurredAtMs = occurredAtMs
        self.merchant = merchant
        self.note = note
        self.latitude = latitude
        self.longitude = longitude
        self.placeName = placeName
        self.districtName = districtName
    }
}

public struct GeoSpendingCluster: Sendable, Equatable, Identifiable {
    public let id: String
    public let centerLatitude: Double
    public let centerLongitude: Double
    public let displayTitle: String
    public let districtName: String?
    public let totalAmountMinor: Int64
    public let transactionCount: Int
    public let points: [GeoSpendingPoint]

    public init(
        id: String,
        centerLatitude: Double,
        centerLongitude: Double,
        displayTitle: String,
        districtName: String?,
        totalAmountMinor: Int64,
        transactionCount: Int,
        points: [GeoSpendingPoint]
    ) {
        self.id = id
        self.centerLatitude = centerLatitude
        self.centerLongitude = centerLongitude
        self.displayTitle = displayTitle
        self.districtName = districtName
        self.totalAmountMinor = totalAmountMinor
        self.transactionCount = transactionCount
        self.points = points
    }
}

public struct DistrictSpendRank: Sendable, Equatable, Identifiable {
    public var id: String { districtName }
    public let districtName: String
    public let totalAmountMinor: Int64
    public let count: Int

    public init(districtName: String, totalAmountMinor: Int64, count: Int) {
        self.districtName = districtName
        self.totalAmountMinor = totalAmountMinor
        self.count = count
    }
}

/// Manages spatial spending footprints on transactions (strictly local geo metadata).
public struct GeoSpendingService: Sendable {
    private let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    public func attachLocation(
        transactionID: UUID,
        latitude: Double,
        longitude: Double,
        placeName: String,
        districtName: String? = nil
    ) throws {
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else {
            return
        }
        let cleanPlace = placeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDistrict = districtName?.trimmingCharacters(in: .whitespacesAndNewlines)
        try database.writer.write { db in
            try db.execute(
                sql: """
                UPDATE transactions
                SET latitude = ?, longitude = ?, place_name = ?, district_name = ?
                WHERE id = ?
                """,
                arguments: [
                    latitude,
                    longitude,
                    cleanPlace.isEmpty ? nil : cleanPlace,
                    (cleanDistrict?.isEmpty == false) ? cleanDistrict : nil,
                    transactionID.uuidString
                ]
            )
        }
    }

    public func listGeoPoints(ledgerID: UUID, limit: Int = 500) throws -> [GeoSpendingPoint] {
        try database.reader.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, amount_minor, occurred_at, merchant, note, latitude, longitude, place_name, district_name
                FROM transactions
                WHERE ledger_id = ?
                  AND kind = 'expense'
                  AND deleted_at IS NULL
                  AND latitude IS NOT NULL
                  AND longitude IS NOT NULL
                ORDER BY occurred_at DESC
                LIMIT ?
                """,
                arguments: [ledgerID.uuidString, limit]
            )
            return rows.compactMap { row in
                guard let idStr: String = row["id"],
                      let id = UUID(uuidString: idStr),
                      let lat: Double = row["latitude"],
                      let lon: Double = row["longitude"] else {
                    return nil
                }
                let merchant: String? = row["merchant"]
                let place: String? = row["place_name"]
                let resolvedPlace = (place?.isEmpty == false ? place! : (merchant?.isEmpty == false ? merchant! : "消费地标"))
                return GeoSpendingPoint(
                    id: id,
                    amountMinor: row["amount_minor"] ?? 0,
                    occurredAtMs: row["occurred_at"] ?? 0,
                    merchant: merchant,
                    note: row["note"],
                    latitude: lat,
                    longitude: lon,
                    placeName: resolvedPlace,
                    districtName: row["district_name"]
                )
            }
        }
    }

    /// Clusters nearby geo points into ~300m spatial hotspots for 3D map bubbles.
    public func hotspotClusters(ledgerID: UUID) throws -> [GeoSpendingCluster] {
        let points = try listGeoPoints(ledgerID: ledgerID)
        var buckets: [String: [GeoSpendingPoint]] = [:]
        // ~0.003 deg ≈ 300m
        let step = 0.003
        for pt in points {
            let latKey = Int((pt.latitude / step).rounded())
            let lonKey = Int((pt.longitude / step).rounded())
            buckets["\(latKey)_\(lonKey)", default: []].append(pt)
        }

        return buckets.map { key, group in
            let avgLat = group.reduce(0.0) { $0 + $1.latitude } / Double(group.count)
            let avgLon = group.reduce(0.0) { $0 + $1.longitude } / Double(group.count)
            let total = group.reduce(Int64(0)) { $0 + $1.amountMinor }
            let primaryPlace = group.first?.placeName ?? "商圈热点"
            let district = group.compactMap(\.districtName).first
            return GeoSpendingCluster(
                id: key,
                centerLatitude: avgLat,
                centerLongitude: avgLon,
                displayTitle: group.count > 1 ? "\(primaryPlace) 等\(group.count)笔" : primaryPlace,
                districtName: district,
                totalAmountMinor: total,
                transactionCount: group.count,
                points: group
            )
        }
        .sorted { $0.totalAmountMinor > $1.totalAmountMinor }
    }

    public func districtRanking(ledgerID: UUID) throws -> [DistrictSpendRank] {
        let points = try listGeoPoints(ledgerID: ledgerID)
        var map: [String: (amount: Int64, count: Int)] = [:]
        for pt in points {
            let key = (pt.districtName?.isEmpty == false ? pt.districtName! : pt.placeName)
            var cur = map[key] ?? (0, 0)
            cur.amount += pt.amountMinor
            cur.count += 1
            map[key] = cur
        }
        return map
            .map { DistrictSpendRank(districtName: $0.key, totalAmountMinor: $0.value.amount, count: $0.value.count) }
            .sorted { $0.totalAmountMinor > $1.totalAmountMinor }
    }
}
