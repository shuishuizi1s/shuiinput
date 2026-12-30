import XCTest
import ShuiShuiLogic
import ShuiShuiRimeObjC

extension RimeEngineTests {
    /// No candidate selections here. Keep both runs independent of user history.
    func checkT9Sentences(_ bridge: SSRimeBridge) throws {
        for (name, cases) in [("development", Self.development), ("validation", Self.validation)] {
            let samples = cases.split(separator: "\n")
            var before = 0, after = 0, topThree = 0
            var misses = [String]()
            for sample in samples {
                let parts = sample.split(separator: " ", maxSplits: 1)
                let expected = String(parts[0])
                let session = T9PinyinSession()
                let digits = T9PinyinSession.digits(for: String(parts[1]))
                digits.forEach { session.appendDigit($0) }
                bridge.clearComposition()
                let raw = try XCTUnwrap(bridge.replaceInput(digits, candidateLimit: 20))
                let original = raw.candidates.map { Candidate(index: $0.index, text: $0.text, comment: $0.comment) }
                let ranked = session.rankedCandidates(original)
                if original.first?.text == expected { before += 1 }
                if ranked.first?.text == expected { after += 1 }
                else { misses.append(expected + "→" + (ranked.first?.text ?? "")) }
                if ranked.prefix(3).contains(where: { $0.text == expected }) { topThree += 1 }
                XCTAssertEqual(ranked.filter { !$0.isT9Sentence && !$0.isT9SentencePrefix }, original)
                for item in ranked where item.isT9Sentence {
                    let reading = try XCTUnwrap(item.comment)
                    XCTAssertEqual(T9PinyinSession.digits(for: reading), digits)
                    XCTAssertEqual(reading.split(separator: " ").count, item.text.count)
                }
            }
            print("T9 \(name) (\(samples.count)): Rime \(before), ranked \(after), top 3 \(topThree). \(misses)")
            XCTAssertGreaterThan(after, before, name)
        }
        bridge.clearComposition()
    }

    private static let development = """
    你在干嘛呢 ni zai gan ma ne
    你吃饭了吗 ni chi fan le ma
    我已经到家了 wo yi jing dao jia le
    你什么时候回来 ni shen me shi hou hui lai
    今天晚上吃什么 jin tian wan shang chi shen me
    我们明天一起去吧 wo men ming tian yi qi qu ba
    我想喝奶茶 wo xiang he nai cha
    你也太可爱了吧 ni ye tai ke ai le ba
    这也太搞笑了吧 zhe ye tai gao xiao le ba
    这个真的很好笑 zhe ge zhen de hen hao xiao
    我今天有点累 wo jin tian you dian lei
    你怎么还没睡 ni zen me hai mei shui
    明天早上几点起床 ming tian zao shang ji dian qi chuang
    我马上就到了 wo ma shang jiu dao le
    我们一起去吃饭吧 wo men yi qi qu chi fan ba
    这件衣服真好看 zhe jian yi fu zhen hao kan
    今天天气真不错 jin tian tian qi zhen bu cuo
    你觉得怎么样 ni jue de zen me yang
    我也不知道为什么 wo ye bu zhi dao wei shen me
    你现在在哪里 ni xian zai zai na li
    我想去北京旅游 wo xiang qu bei jing lv you
    明天可能会下雨 ming tian ke neng hui xia yu
    周末有什么安排 zhou mo you shen me an pai
    别忘了带雨伞 bie wang le dai yu san
    我刚刚下班 wo gang gang xia ban
    有空给我打电话 you kong gei wo da dian hua
    今天不想上班 jin tian bu xiang shang ban
    我好想你啊 wo hao xiang ni a
    这也太离谱了吧 zhe ye tai li pu le ba
    你可以帮我一下吗 ni ke yi bang wo yi xia ma
    等一下我就回来 deng yi xia wo jiu hui lai
    早点休息吧 zao dian xiu xi ba
    晚上一起看电影吗 wan shang yi qi kan dian ying ma
    这个多少钱 zhe ge duo shao qian
    我在地铁上 wo zai di tie shang
    我要去睡觉了 wo yao qu shui jiao le
    你到家了没有 ni dao jia le mei you
    这个也太贵了吧 zhe ge ye tai gui le ba
    你怎么知道的 ni zen me zhi dao de
    最近工作怎么样 zui jin gong zuo zen me yang
    帮我拿一下快递 bang wo na yi xia kuai di
    手机快没电了 shou ji kuai mei dian le
    你把地址发给我 ni ba di zhi fa gei wo
    今天的会议取消了 jin tian de hui yi qu xiao le
    我先去洗个澡 wo xian qu xi ge zao
    大家都很开心 da jia dou hen kai xin
    等会儿再说吧 deng hui er zai shuo ba
    我还在路上 wo hai zai lu shang
    我明天要去上海 wo ming tian yao qu shang hai
    这是什么情况 zhe shi shen me qing kuang
    """

    private static let validation = """
    你今天过得怎么样 ni jin tian guo de zen me yang
    我们下次再聊吧 wo men xia ci zai liao ba
    刚才没看到消息 gang cai mei kan dao xiao xi
    我在楼下等你 wo zai lou xia deng ni
    周六要不要出来玩 zhou liu yao bu yao chu lai wan
    东西已经收到了 dong xi yi jing shou dao le
    我给你买了早餐 wo gei ni mai le zao can
    下班以后一起走吧 xia ban yi hou yi qi zou ba
    明天再联系你 ming tian zai lian xi ni
    今天怎么这么冷 jin tian zen me zhe me leng
    你有没有时间 ni you mei you shi jian
    我还没吃早饭 wo hai mei chi zao fan
    我给你发个定位 wo gei ni fa ge ding wei
    你快点过来吧 ni kuai dian guo lai ba
    这个电影太无聊了 zhe ge dian ying tai wu liao le
    你要不要喝咖啡 ni yao bu yao he ka fei
    我现在有点忙 wo xian zai you dian mang
    你记得带钥匙 ni ji de dai yao shi
    这个地方太远了 zhe ge di fang tai yuan le
    好久不见了 hao jiu bu jian le
    你先回家吧 ni xian hui jia ba
    我越来越喜欢这里了 wo yue lai yue xi huan zhe li le
    快递到了吗 kuai di dao le ma
    再给我五分钟 zai gei wo wu fen zhong
    我们去哪里吃饭 wo men qu na li chi fan
    """
}
