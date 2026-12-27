import Foundation

struct WeatherCity: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let region: String
    let pinyin: String
    let latitude: Double
    let longitude: Double
}

/// Offline catalog of 112 major Chinese and international cities for VPN-proof manual city selection (zero IP fallback).
enum CityCatalog {
    static let all: [WeatherCity] = [
        // Municipalities & Tier-1 / Major Hubs
        WeatherCity(id: "beijing", name: "北京", region: "北京", pinyin: "beijing bj", latitude: 39.9042, longitude: 116.4074),
        WeatherCity(id: "shanghai", name: "上海", region: "上海", pinyin: "shanghai sh", latitude: 31.2304, longitude: 121.4737),
        WeatherCity(id: "guangzhou", name: "广州", region: "广东", pinyin: "guangzhou gz", latitude: 23.1291, longitude: 113.2644),
        WeatherCity(id: "shenzhen", name: "深圳", region: "广东", pinyin: "shenzhen sz", latitude: 22.5431, longitude: 114.0579),
        WeatherCity(id: "tianjin", name: "天津", region: "天津", pinyin: "tianjin tj", latitude: 39.0842, longitude: 117.2010),
        WeatherCity(id: "chongqing", name: "重庆", region: "重庆", pinyin: "chongqing cq", latitude: 29.5630, longitude: 106.5516),
        WeatherCity(id: "hongkong", name: "香港", region: "香港", pinyin: "xianggang hk hongkong", latitude: 22.3193, longitude: 114.1694),
        WeatherCity(id: "macau", name: "澳门", region: "澳门", pinyin: "aomen macau mo", latitude: 22.1987, longitude: 113.5439),
        WeatherCity(id: "taipei", name: "台北", region: "台湾", pinyin: "taibei taipei", latitude: 25.0330, longitude: 121.5654),
        WeatherCity(id: "kaohsiung", name: "高雄", region: "台湾", pinyin: "gaoxiong kaohsiung", latitude: 22.6273, longitude: 120.3014),
        // East China
        WeatherCity(id: "hangzhou", name: "杭州", region: "浙江", pinyin: "hangzhou hz", latitude: 30.2741, longitude: 120.1551),
        WeatherCity(id: "ningbo", name: "宁波", region: "浙江", pinyin: "ningbo nb", latitude: 29.8683, longitude: 121.5440),
        WeatherCity(id: "wenzhou", name: "温州", region: "浙江", pinyin: "wenzhou wz", latitude: 27.9943, longitude: 120.6994),
        WeatherCity(id: "jiaxing", name: "嘉兴", region: "浙江", pinyin: "jiaxing jx", latitude: 30.7461, longitude: 120.7555),
        WeatherCity(id: "shaoxing", name: "绍兴", region: "浙江", pinyin: "shaoxing sx", latitude: 30.0303, longitude: 120.5802),
        WeatherCity(id: "jinhua", name: "金华", region: "浙江", pinyin: "jinhua jh", latitude: 29.0791, longitude: 119.6474),
        WeatherCity(id: "taizhou_zj", name: "台州", region: "浙江", pinyin: "taizhou tz", latitude: 28.6564, longitude: 121.4208),
        WeatherCity(id: "nanjing", name: "南京", region: "江苏", pinyin: "nanjing nj", latitude: 32.0603, longitude: 118.7969),
        WeatherCity(id: "suzhou", name: "苏州", region: "江苏", pinyin: "suzhou sz", latitude: 31.2989, longitude: 120.5853),
        WeatherCity(id: "wuxi", name: "无锡", region: "江苏", pinyin: "wuxi wx", latitude: 31.4912, longitude: 120.3119),
        WeatherCity(id: "changzhou", name: "常州", region: "江苏", pinyin: "changzhou cz", latitude: 31.8112, longitude: 119.9741),
        WeatherCity(id: "nantong", name: "南通", region: "江苏", pinyin: "nantong nt", latitude: 31.9802, longitude: 120.8943),
        WeatherCity(id: "yangzhou", name: "扬州", region: "江苏", pinyin: "yangzhou yz", latitude: 32.3942, longitude: 119.4129),
        WeatherCity(id: "xuzhou", name: "徐州", region: "江苏", pinyin: "xuzhou xz", latitude: 34.2058, longitude: 117.2841),
        WeatherCity(id: "hefei", name: "合肥", region: "安徽", pinyin: "hefei hf", latitude: 31.8206, longitude: 117.2272),
        WeatherCity(id: "wuhu", name: "芜湖", region: "安徽", pinyin: "wuhu wh", latitude: 31.3529, longitude: 118.4329),
        WeatherCity(id: "fuzhou", name: "福州", region: "福建", pinyin: "fuzhou fz", latitude: 26.0745, longitude: 119.2965),
        WeatherCity(id: "xiamen", name: "厦门", region: "福建", pinyin: "xiamen xm", latitude: 24.4798, longitude: 118.0894),
        WeatherCity(id: "quanzhou", name: "泉州", region: "福建", pinyin: "quanzhou qz", latitude: 24.8741, longitude: 118.6757),
        WeatherCity(id: "jinan", name: "济南", region: "山东", pinyin: "jinan jn", latitude: 36.6512, longitude: 117.1201),
        WeatherCity(id: "qingdao", name: "青岛", region: "山东", pinyin: "qingdao qd", latitude: 36.0671, longitude: 120.3826),
        WeatherCity(id: "yantai", name: "烟台", region: "山东", pinyin: "yantai yt", latitude: 37.4638, longitude: 121.4479),
        WeatherCity(id: "weifang", name: "潍坊", region: "山东", pinyin: "weifang wf", latitude: 36.7069, longitude: 119.1618),
        WeatherCity(id: "weihai", name: "威海", region: "山东", pinyin: "weihai wh", latitude: 37.5131, longitude: 122.1204),
        WeatherCity(id: "nanchang", name: "南昌", region: "江西", pinyin: "nanchang nc", latitude: 28.6829, longitude: 115.8582),
        WeatherCity(id: "ganzhou", name: "赣州", region: "江西", pinyin: "ganzhou gz", latitude: 25.8318, longitude: 114.9336),
        // South China
        WeatherCity(id: "foshan", name: "佛山", region: "广东", pinyin: "foshan fs", latitude: 23.0215, longitude: 113.1214),
        WeatherCity(id: "dongguan", name: "东莞", region: "广东", pinyin: "dongguan dg", latitude: 23.0207, longitude: 113.7518),
        WeatherCity(id: "zhuhai", name: "珠海", region: "广东", pinyin: "zhuhai zh", latitude: 22.2707, longitude: 113.5767),
        WeatherCity(id: "zhongshan", name: "中山", region: "广东", pinyin: "zhongshan zs", latitude: 22.5176, longitude: 113.3928),
        WeatherCity(id: "huizhou", name: "惠州", region: "广东", pinyin: "huizhou hz", latitude: 23.1118, longitude: 114.4162),
        WeatherCity(id: "shantou", name: "汕头", region: "广东", pinyin: "shantou st", latitude: 23.3541, longitude: 116.6819),
        WeatherCity(id: "zhanjiang", name: "湛江", region: "广东", pinyin: "zhanjiang zj", latitude: 21.2707, longitude: 110.3594),
        WeatherCity(id: "jiangmen", name: "江门", region: "广东", pinyin: "jiangmen jm", latitude: 22.5787, longitude: 113.0819),
        WeatherCity(id: "nanning", name: "南宁", region: "广西", pinyin: "nanning nn", latitude: 22.8170, longitude: 108.3665),
        WeatherCity(id: "guilin", name: "桂林", region: "广西", pinyin: "guilin gl", latitude: 25.2736, longitude: 110.2900),
        WeatherCity(id: "liuzhou", name: "柳州", region: "广西", pinyin: "liuzhou lz", latitude: 24.3255, longitude: 109.4159),
        WeatherCity(id: "haikou", name: "海口", region: "海南", pinyin: "haikou hk", latitude: 20.0440, longitude: 110.1983),
        WeatherCity(id: "sanya", name: "三亚", region: "海南", pinyin: "sanya sy", latitude: 18.2528, longitude: 109.5120),
        // Central China
        WeatherCity(id: "wuhan", name: "武汉", region: "湖北", pinyin: "wuhan wh", latitude: 30.5928, longitude: 114.3055),
        WeatherCity(id: "yichang", name: "宜昌", region: "湖北", pinyin: "yichang yc", latitude: 30.6920, longitude: 111.2865),
        WeatherCity(id: "xiangyang", name: "襄阳", region: "湖北", pinyin: "xiangyang xy", latitude: 32.0090, longitude: 112.1224),
        WeatherCity(id: "changsha", name: "长沙", region: "湖南", pinyin: "changsha cs", latitude: 28.2282, longitude: 112.9388),
        WeatherCity(id: "zhuzhou", name: "株洲", region: "湖南", pinyin: "zhuzhou zz", latitude: 27.8274, longitude: 113.1338),
        WeatherCity(id: "zhengzhou", name: "郑州", region: "河南", pinyin: "zhengzhou zz", latitude: 34.7466, longitude: 113.6254),
        WeatherCity(id: "luoyang", name: "洛阳", region: "河南", pinyin: "luoyang ly", latitude: 34.6197, longitude: 112.4540),
        WeatherCity(id: "kaifeng", name: "开封", region: "河南", pinyin: "kaifeng kf", latitude: 34.7972, longitude: 114.3076),
        // Southwest China
        WeatherCity(id: "chengdu", name: "成都", region: "四川", pinyin: "chengdu cd", latitude: 30.5728, longitude: 104.0668),
        WeatherCity(id: "mianyang", name: "绵阳", region: "四川", pinyin: "mianyang my", latitude: 31.4675, longitude: 104.6791),
        WeatherCity(id: "leshan", name: "乐山", region: "四川", pinyin: "leshan ls", latitude: 29.5521, longitude: 103.7656),
        WeatherCity(id: "kunming", name: "昆明", region: "云南", pinyin: "kunming km", latitude: 24.8801, longitude: 102.8329),
        WeatherCity(id: "dali", name: "大理", region: "云南", pinyin: "dali dl", latitude: 25.6065, longitude: 100.2676),
        WeatherCity(id: "lijiang", name: "丽江", region: "云南", pinyin: "lijiang lj", latitude: 26.8550, longitude: 100.2278),
        WeatherCity(id: "guiyang", name: "贵阳", region: "贵州", pinyin: "guiyang gy", latitude: 26.6470, longitude: 106.6302),
        WeatherCity(id: "lhasa", name: "拉萨", region: "西藏", pinyin: "lasa lhasa ls", latitude: 29.6500, longitude: 91.1000),
        // North & Northeast China
        WeatherCity(id: "shijiazhuang", name: "石家庄", region: "河北", pinyin: "shijiazhuang sjz", latitude: 38.0428, longitude: 114.5149),
        WeatherCity(id: "tangshan", name: "唐山", region: "河北", pinyin: "tangshan ts", latitude: 39.6309, longitude: 118.1802),
        WeatherCity(id: "baoding", name: "保定", region: "河北", pinyin: "baoding bd", latitude: 38.8740, longitude: 115.4646),
        WeatherCity(id: "qinhuangdao", name: "秦皇岛", region: "河北", pinyin: "qinhuangdao qhd", latitude: 39.9354, longitude: 119.5996),
        WeatherCity(id: "taiyuan", name: "太原", region: "山西", pinyin: "taiyuan ty", latitude: 37.8706, longitude: 112.5489),
        WeatherCity(id: "datong", name: "大同", region: "山西", pinyin: "datong dt", latitude: 40.0768, longitude: 113.3001),
        WeatherCity(id: "hohhot", name: "呼和浩特", region: "内蒙古", pinyin: "huhehaote hhht", latitude: 40.8426, longitude: 111.7492),
        WeatherCity(id: "baotou", name: "包头", region: "内蒙古", pinyin: "baotou bt", latitude: 40.6574, longitude: 109.8404),
        WeatherCity(id: "shenyang", name: "沈阳", region: "辽宁", pinyin: "shenyang sy", latitude: 41.8057, longitude: 123.4315),
        WeatherCity(id: "dalian", name: "大连", region: "辽宁", pinyin: "dalian dl", latitude: 38.9140, longitude: 121.6147),
        WeatherCity(id: "changchun", name: "长春", region: "吉林", pinyin: "changchun cc", latitude: 43.8171, longitude: 125.3235),
        WeatherCity(id: "jilin", name: "吉林", region: "吉林", pinyin: "jilin jl", latitude: 43.8379, longitude: 126.5496),
        WeatherCity(id: "harbin", name: "哈尔滨", region: "黑龙江", pinyin: "haerbin heb harbin", latitude: 45.8038, longitude: 126.5350),
        WeatherCity(id: "daqing", name: "大庆", region: "黑龙江", pinyin: "daqing dq", latitude: 46.5893, longitude: 125.1046),
        // Northwest China
        WeatherCity(id: "xian", name: "西安", region: "陕西", pinyin: "xian xa", latitude: 34.3416, longitude: 108.9398),
        WeatherCity(id: "xianyang", name: "咸阳", region: "陕西", pinyin: "xianyang xy", latitude: 34.3296, longitude: 108.7090),
        WeatherCity(id: "lanzhou", name: "兰州", region: "甘肃", pinyin: "lanzhou lz", latitude: 36.0611, longitude: 103.8343),
        WeatherCity(id: "xining", name: "西宁", region: "青海", pinyin: "xining xn", latitude: 36.6171, longitude: 101.7782),
        WeatherCity(id: "yinchuan", name: "银川", region: "宁夏", pinyin: "yinchuan yc", latitude: 38.4872, longitude: 106.2309),
        WeatherCity(id: "urumqi", name: "乌鲁木齐", region: "新疆", pinyin: "wulumuqi wlmq urumqi", latitude: 43.8256, longitude: 87.6168),
        WeatherCity(id: "kashgar", name: "喀什", region: "新疆", pinyin: "kashi kashgar ks", latitude: 39.4677, longitude: 75.9898),
        // Popular International Cities
        WeatherCity(id: "tokyo", name: "东京", region: "日本", pinyin: "dongjing tokyo", latitude: 35.6762, longitude: 139.6503),
        WeatherCity(id: "osaka", name: "大阪", region: "日本", pinyin: "daban osaka", latitude: 34.6937, longitude: 135.5023),
        WeatherCity(id: "kyoto", name: "京都", region: "日本", pinyin: "jingdu kyoto", latitude: 35.0116, longitude: 135.7681),
        WeatherCity(id: "sapporo", name: "札幌", region: "日本", pinyin: "zhahuang sapporo", latitude: 43.0618, longitude: 141.3545),
        WeatherCity(id: "seoul", name: "首尔", region: "韩国", pinyin: "shouer seoul", latitude: 37.5665, longitude: 126.9780),
        WeatherCity(id: "busan", name: "釜山", region: "韩国", pinyin: "fushan busan", latitude: 35.1796, longitude: 129.0756),
        WeatherCity(id: "singapore", name: "新加坡", region: "新加坡", pinyin: "xinjiapo singapore sg", latitude: 1.3521, longitude: 103.8198),
        WeatherCity(id: "kualalumpur", name: "吉隆坡", region: "马来西亚", pinyin: "jilongpo kl kualalumpur", latitude: 3.1390, longitude: 101.6869),
        WeatherCity(id: "bangkok", name: "曼谷", region: "泰国", pinyin: "mangu bangkok", latitude: 13.7563, longitude: 100.5018),
        WeatherCity(id: "sydney", name: "悉尼", region: "澳大利亚", pinyin: "xini sydney", latitude: -33.8688, longitude: 151.2093),
        WeatherCity(id: "melbourne", name: "墨尔本", region: "澳大利亚", pinyin: "moerben melbourne", latitude: -37.8136, longitude: 144.9631),
        WeatherCity(id: "auckland", name: "奥克兰", region: "新西兰", pinyin: "aokelan auckland", latitude: -36.8509, longitude: 174.7645),
        WeatherCity(id: "london", name: "伦敦", region: "英国", pinyin: "lundun london", latitude: 51.5072, longitude: -0.1276),
        WeatherCity(id: "paris", name: "巴黎", region: "法国", pinyin: "bali paris", latitude: 48.8566, longitude: 2.3522),
        WeatherCity(id: "berlin", name: "柏林", region: "德国", pinyin: "bolin berlin", latitude: 52.5200, longitude: 13.4050),
        WeatherCity(id: "zurich", name: "苏黎世", region: "瑞士", pinyin: "sulishi zurich", latitude: 47.3769, longitude: 8.5417),
        WeatherCity(id: "amsterdam", name: "阿姆斯特丹", region: "荷兰", pinyin: "amusitedan amsterdam", latitude: 52.3676, longitude: 4.9041),
        WeatherCity(id: "newyork", name: "纽约", region: "美国", pinyin: "niuyue nyc newyork", latitude: 40.7128, longitude: -74.0060),
        WeatherCity(id: "sanfrancisco", name: "旧金山", region: "美国", pinyin: "jiujinshan sf sanfrancisco", latitude: 37.7749, longitude: -122.4194),
        WeatherCity(id: "losangeles", name: "洛杉矶", region: "美国", pinyin: "luoshanji la losangeles", latitude: 34.0522, longitude: -118.2437),
        WeatherCity(id: "seattle", name: "西雅图", region: "美国", pinyin: "xiyatu seattle", latitude: 47.6062, longitude: -122.3321),
        WeatherCity(id: "vancouver", name: "温哥华", region: "加拿大", pinyin: "wengehua vancouver", latitude: 49.2827, longitude: -123.1207),
        WeatherCity(id: "toronto", name: "多伦多", region: "加拿大", pinyin: "duolunduo toronto", latitude: 43.6532, longitude: -79.3832),
        WeatherCity(id: "dubai", name: "迪拜", region: "阿联酋", pinyin: "dibai dubai", latitude: 25.2048, longitude: 55.2708)
    ]

    static func search(_ query: String) -> [WeatherCity] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { city in
            city.name.lowercased().contains(q)
                || city.region.lowercased().contains(q)
                || city.pinyin.lowercased().contains(q)
        }
    }

    /// Finds the nearest catalog city within ~150 km using latitude-corrected equirectangular distance.
    static func nearest(latitude: Double, longitude: Double, maxKm: Double = 150.0) -> WeatherCity? {
        let cosLat = cos(latitude * .pi / 180.0)
        let kmPerDeg = 111.32
        var best: (city: WeatherCity, km: Double)?
        for city in all {
            let dLat = (city.latitude - latitude) * kmPerDeg
            let dLon = (city.longitude - longitude) * kmPerDeg * cosLat
            let dist = hypot(dLat, dLon)
            if dist <= maxKm, best == nil || dist < best!.km {
                best = (city, dist)
            }
        }
        return best?.city
    }
}
