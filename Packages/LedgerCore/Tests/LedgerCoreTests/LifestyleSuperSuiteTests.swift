import Foundation
import Testing
@testable import LedgerCore

@Suite("M2-M5 Geo Map, Special Projects, Gamification Island & Voice Concierge Tests")
struct LifestyleSuperSuiteTests {
    @Test("GeoSpendingService attaches coordinates, clusters nearby hotspots, and ranks districts")
    func geoClusteringAndRanking() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let geo = GeoSpendingService(database: db)

        let card = try accRepo.createAccount(
            CreateAccountInput(ledgerID: boot.ledgerID, name: "借记卡", type: .debitCard, initialBalanceMinor: 500_000, actorID: boot.userID)
        )
        let t1 = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 12_000, occurredAtMs: 1_760_000_000_000, merchant: "太古里火锅", actorID: boot.userID)
        ).transaction
        let t2 = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 8_000, occurredAtMs: 1_760_010_000_000, merchant: "太古里咖啡", actorID: boot.userID)
        ).transaction
        let t3 = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 3_000, occurredAtMs: 1_760_020_000_000, merchant: "西湖茶馆", actorID: boot.userID)
        ).transaction

        try geo.attachLocation(transactionID: t1.id, latitude: 30.6531, longitude: 104.0812, placeName: "春熙路太古里", districtName: "锦江区")
        try geo.attachLocation(transactionID: t2.id, latitude: 30.6533, longitude: 104.0814, placeName: "春熙路太古里", districtName: "锦江区")
        try geo.attachLocation(transactionID: t3.id, latitude: 30.2590, longitude: 120.1300, placeName: "西湖景区", districtName: "西湖区")

        let clusters = try geo.hotspotClusters(ledgerID: boot.ledgerID)
        #expect(clusters.count == 2)
        #expect(clusters[0].totalAmountMinor == 20_000)
        #expect(clusters[0].transactionCount == 2)

        let districts = try geo.districtRanking(ledgerID: boot.ledgerID)
        #expect(districts.first?.districtName == "锦江区")
        #expect(districts.first?.totalAmountMinor == 20_000)
    }

    @Test("SpecialProjectRepository seeds template stages, computes per-person spend & stage over-budget flags")
    func specialProjectLifecycle() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let repo = SpecialProjectRepository(database: db)

        let trip = try repo.createProject(
            ledgerID: boot.ledgerID,
            title: "东京 7 日游",
            templateKind: .travel,
            totalBudgetMinor: 1_000_000, // 10,000 CNY
            participantCount: 2
        )
        let initial = try repo.projectDetail(projectID: trip.id)
        #expect(initial.stages.count == 5)
        let flightStage = initial.stages[0].stage

        // Equal stage budget = 200_000; spend 300_000 -> over budget!
        _ = try repo.addExpense(projectID: trip.id, stageID: flightStage.id, title: "往返机票", amountMinor: 300_000, paidByName: "我")
        _ = try repo.addExpense(projectID: trip.id, stageID: initial.stages[1].stage.id, title: "新宿酒店", amountMinor: 100_000, paidByName: "伴侣")

        let detail = try repo.projectDetail(projectID: trip.id)
        #expect(detail.totalSpentMinor == 400_000)
        #expect(detail.perPersonMinor == 200_000)
        #expect(detail.remainingBudgetMinor == 600_000)
        #expect(detail.stages[0].isOverBudget == true)
    }

    @Test("GamificationEngine computes island level, badges, quests, claim rewards, and shop unlocks")
    func gamificationLoop() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let wishRepo = CoolingWishlistRepository(database: db)
        let engine = GamificationEngine(database: db)

        let card = try accRepo.createAccount(
            CreateAccountInput(ledgerID: boot.ledgerID, name: "借记卡", type: .debitCard, initialBalanceMinor: 200_000, actorID: boot.userID)
        )
        _ = try txRepo.createExpense(
            CreateExpenseInput(ledgerID: boot.ledgerID, accountID: card.id, amountMinor: 2_500, occurredAtMs: currentTimestampMs(), merchant: "午饭", actorID: boot.userID)
        )
        let wish = try wishRepo.addItem(ledgerID: boot.ledgerID, title: "冲动盲盒", amountMinor: 30_000)
        _ = try wishRepo.markAvoided(id: wish.id)

        let snap1 = try engine.loadSnapshot(ledgerID: boot.ledgerID)
        #expect(snap1.badges.first(where: { $0.id == "first_tx" })?.isUnlocked == true)
        #expect(snap1.badges.first(where: { $0.id == "cooler_master" })?.isUnlocked == true)

        let avoidQuest = try #require(snap1.challenges.first { $0.challenge.code == "avoid_impulse_1" })
        #expect(avoidQuest.isReadyToClaim == true)

        let snap2 = try engine.claimChallengeReward(ledgerID: boot.ledgerID, challengeID: avoidQuest.challenge.id)
        #expect(snap2.totalXP > snap1.totalXP)
        #expect(snap2.availableCoins >= 60)

        let snap3 = try engine.unlockShopItem(ledgerID: boot.ledgerID, itemID: "glass_tree")
        #expect(snap3.unlockedShopItemIDs.contains("glass_tree"))
        #expect(snap3.availableCoins == snap2.availableCoins - 60)
    }

    @Test("VoiceConciergeEngine executes multi-intent utterances and contextual amount corrections")
    func voiceConciergeMultiIntentAndCorrection() throws {
        let db = try DatabaseManager.inMemory()
        let boot = try db.bootstrapDefaultPersonalLedger(localUserID: UUID())
        let accRepo = AccountRepository(database: db)
        let txRepo = TransactionRepository(database: db)
        let wishRepo = CoolingWishlistRepository(database: db)
        let concierge = VoiceConciergeEngine(database: db)

        let card = try accRepo.createAccount(
            CreateAccountInput(ledgerID: boot.ledgerID, name: "微信", type: .digitalWallet, initialBalanceMinor: 500_000, actorID: boot.userID)
        )

        let turn1 = try concierge.executeTurn(
            utterance: "中午吃面28，下午打车35，看看本月花了多少，再把1999的耳机放进冷静期",
            ledgerID: boot.ledgerID,
            actorID: boot.userID,
            defaultAccountID: card.id,
            lastCreatedTransactionID: nil,
            persona: .sharpTongue
        )
        #expect(turn1.createdTransactionIDs.count == 2)
        #expect(turn1.createdWishlistIDs.count == 1)
        #expect(turn1.assistantReply.contains("28"))
        #expect(turn1.assistantReply.contains("35"))
        #expect(turn1.assistantReply.contains("冷静期"))
        #expect(try wishRepo.listItems(ledgerID: boot.ledgerID).count == 1)

        // Follow-up contextual correction
        let turn2 = try concierge.executeTurn(
            utterance: "刚才那笔改成 42 块",
            ledgerID: boot.ledgerID,
            actorID: boot.userID,
            defaultAccountID: card.id,
            lastCreatedTransactionID: turn1.createdTransactionIDs.last
        )
        #expect(turn2.assistantReply.contains("42"))
        let updatedTx = try txRepo.fetchLedgerTransactions(ledgerID: boot.ledgerID, fromMs: nil, toMs: nil)
            .first(where: { $0.transaction.id == turn1.createdTransactionIDs.last })?.transaction
        #expect(updatedTx?.amountMinor == 4_200)
    }
}
