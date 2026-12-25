import CoreLocation
import LedgerCore
import MapKit
import SwiftUI

@Observable
@MainActor
final class OneShotLocationFetcher {
    var isLocating = false
    var errorMessage: String?

    private let bridge = LocationDelegateBridge()

    func requestCurrentLocation(onResult: @escaping @MainActor (CLLocationCoordinate2D) -> Void) {
        isLocating = true
        errorMessage = nil
        bridge.request { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isLocating = false
                switch result {
                case .success(let coord):
                    onResult(coord)
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }
}

private final class LocationDelegateBridge: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let manager = CLLocationManager()
    private let lock = NSLock()
    private var completion: (@Sendable (Result<CLLocationCoordinate2D, Error>) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func request(completion: @escaping @Sendable (Result<CLLocationCoordinate2D, Error>) -> Void) {
        lock.withLock { self.completion = completion }
        let status = manager.authorizationStatus
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.requestLocation()
        } else {
            finish(.failure(NSError(domain: "Location", code: 1, userInfo: [NSLocalizedDescriptionKey: "请在系统设置中开启「使用 App 期间定位」权限。"])))
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.requestLocation()
        } else if status == .denied || status == .restricted {
            finish(.failure(NSError(domain: "Location", code: 2, userInfo: [NSLocalizedDescriptionKey: "定位权限未开启。"])))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let coord = locations.last?.coordinate {
            finish(.success(coord))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(.failure(error))
    }

    private nonisolated func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
        let cb = lock.withLock { () -> (@Sendable (Result<CLLocationCoordinate2D, Error>) -> Void)? in
            let current = completion
            completion = nil
            return current
        }
        cb?(result)
    }
}

struct SpendingMapView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var clusters: [GeoSpendingCluster] = []
    @State private var districts: [DistrictSpendRank] = []
    @State private var selectedCluster: GeoSpendingCluster?
    @State private var is3DPitch = true
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var showTagRecentSheet = false
    @State private var currencyCode = "CNY"
    @State private var errorMessage: String?

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    mapHeroCard(accent: accent)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 16)
                    }

                    if let cluster = selectedCluster {
                        selectedClusterCard(cluster, accent: accent)
                    }

                    districtRankingCard(accent: accent)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("消费足迹 3D 地图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showTagRecentSheet = true
                } label: {
                    Label("给账单打地标", systemImage: "mappin.and.ellipse")
                }
            }
        }
        .sheet(isPresented: $showTagRecentSheet) {
            TagRecentTransactionLocationSheet(currencyCode: currencyCode) {
                reloadData()
            }
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            reloadData()
        }
    }

    private func mapHeroCard(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("城市消费热力足迹（\(clusters.count) 个商圈气泡）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    is3DPitch.toggle()
                    updateCameraToTopCluster()
                } label: {
                    Label(is3DPitch ? "3D 视角" : "2D 平面", systemImage: is3DPitch ? "view.3d" : "map")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }

            Map(position: $cameraPosition) {
                ForEach(clusters) { cluster in
                    Annotation(
                        cluster.displayTitle,
                        coordinate: CLLocationCoordinate2D(latitude: cluster.centerLatitude, longitude: cluster.centerLongitude)
                    ) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedCluster = cluster
                            }
                        } label: {
                            VStack(spacing: 2) {
                                Text(environment.maskedMoney(cluster.totalAmountMinor, currencyCode: currencyCode))
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule().fill(
                                            selectedCluster?.id == cluster.id ? Color.pink : accent
                                        )
                                    )
                                    .shadow(radius: 4)
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .mapStyle(.standard(elevation: .realistic))
            .frame(height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            if clusters.isEmpty {
                HStack {
                    Text("还没有带坐标的消费记录。点右上角「地标」为近期消费打卡位置，即可点亮你的城市消费地图！")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去打卡") { showTagRecentSheet = true }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private func selectedClusterCard(_ cluster: GeoSpendingCluster, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cluster.displayTitle)
                        .font(.headline.weight(.semibold))
                    if let d = cluster.districtName {
                        Text("所属商圈：\(d)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(environment.maskedMoney(cluster.totalAmountMinor, currencyCode: currencyCode))
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(accent)
            }

            Divider().opacity(0.45)

            ForEach(cluster.points.prefix(8)) { pt in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pt.merchant ?? pt.placeName)
                            .font(.subheadline.weight(.medium))
                        Text(formatShortDateCN(pt.occurredAtMs))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(environment.maskedMoney(pt.amountMinor, currencyCode: currencyCode))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func districtRankingCard(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassSectionHeader(title: "高频消费商圈 / 地点排行", trailing: "\(districts.count) 处")
            if districts.isEmpty {
                Text("暂无商圈统计。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(districts.prefix(10)) { item in
                    HStack {
                        Image(systemName: "mappin.circle.fill")
                            .foregroundStyle(accent)
                        Text(item.districtName)
                            .font(.subheadline.weight(.medium))
                        Text("(\(item.count) 笔)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(environment.maskedMoney(item.totalAmountMinor, currencyCode: currencyCode))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                    }
                }
            }
        }
        .cardContainerStyle(padding: 16, cornerRadius: 22)
    }

    private func reloadData() {
        do {
            let ledgerID = environment.activeLedgerID
            if let ledger = try environment.ledgerRepository.listLedgers().first(where: { $0.id == ledgerID }) {
                currencyCode = ledger.currencyCode
            }
            clusters = try environment.geoSpendingService.hotspotClusters(ledgerID: ledgerID)
            districts = try environment.geoSpendingService.districtRanking(ledgerID: ledgerID)
            if selectedCluster == nil {
                selectedCluster = clusters.first
            }
            updateCameraToTopCluster()
            errorMessage = nil
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }

    private func updateCameraToTopCluster() {
        guard let top = selectedCluster ?? clusters.first else { return }
        let coord = CLLocationCoordinate2D(latitude: top.centerLatitude, longitude: top.centerLongitude)
        cameraPosition = .camera(
            MapCamera(
                centerCoordinate: coord,
                distance: is3DPitch ? 1800 : 4500,
                heading: 0,
                pitch: is3DPitch ? 55 : 0
            )
        )
    }
}

private struct TagRecentTransactionLocationSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    let currencyCode: String
    let onSaved: () -> Void

    @State private var recentExpenses: [TransactionDetail] = []
    @State private var selectedTxID: UUID?
    @State private var placeName = ""
    @State private var districtName = ""
    @State private var latitudeText = "31.2304"
    @State private var longitudeText = "121.4737"
    @State private var locator = OneShotLocationFetcher()
    @State private var errorMessage: String?

    private let quickLandmarks: [(String, String, Double, Double)] = [
        ("上海陆家嘴", "浦东新区", 31.2397, 121.4998),
        ("北京三里屯", "朝阳区", 39.9334, 116.4541),
        ("成都太古里", "锦江区", 30.6531, 104.0812),
        ("深圳南山万象天地", "南山区", 22.5405, 113.9547),
        ("杭州西湖商圈", "上城区", 30.2590, 120.1630)
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("选择近期支出账单") {
                    if recentExpenses.isEmpty {
                        Text("当前账本暂无支出记录。").foregroundStyle(.secondary)
                    } else {
                        Picker("账单", selection: $selectedTxID) {
                            ForEach(recentExpenses) { detail in
                                let tx = detail.transaction
                                Text("\(tx.merchant ?? "支出") · \(Money.format(tx.amountMinor, currencyCode: currencyCode))")
                                    .tag(UUID?.some(tx.id))
                            }
                        }
                    }
                }

                Section("定位坐标与商圈") {
                    Button {
                        locator.requestCurrentLocation { coord in
                            latitudeText = String(format: "%.5f", coord.latitude)
                            longitudeText = String(format: "%.5f", coord.longitude)
                            if placeName.isEmpty { placeName = "当前定位消费点" }
                        }
                    } label: {
                        HStack {
                            if locator.isLocating {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "location.fill")
                            }
                            Text("获取当前 GPS 位置")
                        }
                    }

                    TextField("地点名（如 静安寺 / 太古里）", text: $placeName)
                    TextField("所属商圈 / 区县（如 静安区）", text: $districtName)
                    HStack {
                        TextField("纬度", text: $latitudeText).keyboardType(.decimalPad)
                        TextField("经度", text: $longitudeText).keyboardType(.decimalPad)
                    }
                }

                Section("快捷热门地标预设") {
                    ForEach(quickLandmarks, id: \.0) { lm in
                        Button("\(lm.0)（\(lm.1)）") {
                            placeName = lm.0
                            districtName = lm.1
                            latitudeText = String(lm.2)
                            longitudeText = String(lm.3)
                        }
                    }
                }

                if let msg = errorMessage ?? locator.errorMessage {
                    Text(msg).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("为账单绑定消费地标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(selectedTxID == nil)
                }
            }
            .task {
                recentExpenses = (try? environment.transactionRepository.fetchRecentExpenses(ledgerID: environment.activeLedgerID, limit: 25)) ?? []
                selectedTxID = recentExpenses.first?.id
            }
        }
    }

    private func save() {
        guard let txID = selectedTxID,
              let lat = Double(latitudeText),
              let lon = Double(longitudeText) else {
            errorMessage = "请选择账单并输入有效经纬度。"
            return
        }
        do {
            try environment.geoSpendingService.attachLocation(
                transactionID: txID,
                latitude: lat,
                longitude: lon,
                placeName: placeName.isEmpty ? "消费地标" : placeName,
                districtName: districtName
            )
            environment.notifyMutation()
            onSaved()
            dismiss()
        } catch {
            errorMessage = friendlyAppError(error)
        }
    }
}
