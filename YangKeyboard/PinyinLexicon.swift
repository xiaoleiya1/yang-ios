import Foundation

/// 简易拼音词库（离线、零网络，键盘扩展内存友好）。
/// 两层：单字按音节、常用词按全拼。候选顺序：
/// 常用词 → 单字 → 前缀音节首选字 → 双音节拼接。
/// 6.3 起本文件只提供数据（音节表/词表/英文/
/// 笔画），切分与候选由 ImeEngine 负责；下面的
/// candidates/t9Candidates 为旧实现，已无调用方，
/// 保留仅作对照，勿再接回 UI。
enum PinyinLexicon {

    /// 音节 → 常用字（按常用度排序）。
    static let syllables: [String: String] = [
        "a": "啊阿", "ai": "爱艾碍矮", "an": "安按案暗岸",
        "ang": "昂", "ao": "奥澳傲熬",
        "ba": "把八吧爸拔", "bai": "白百摆拜", "ban": "办半班般板",
        "bang": "帮棒绑", "bao": "包宝报保抱薄", "bei": "被北备倍背杯",
        "ben": "本奔笨", "beng": "崩蹦", "bi": "比必笔币闭避",
        "bian": "边变便编遍", "biao": "表标", "bie": "别",
        "bin": "宾滨", "bing": "并病冰兵饼", "bo": "播波博薄拨",
        "bu": "不部步补布",
        "ca": "擦", "cai": "才菜财材彩裁", "can": "参餐残惨",
        "cang": "藏仓苍", "cao": "草操槽", "ce": "测侧策册",
        "cen": "岑", "ceng": "曾层蹭", "cha": "查茶差插察",
        "chai": "拆柴", "chan": "产单缠铲", "chang": "长常场唱厂尝",
        "chao": "超朝潮吵炒", "che": "车彻撤", "chen": "陈沉晨衬趁",
        "cheng": "成程城承诚称乘", "chi": "吃持迟池尺赤翅",
        "chong": "重冲充宠", "chou": "抽愁丑臭筹", "chu": "出除处初触储",
        "chuan": "传穿船串喘", "chuang": "创窗床闯", "chui": "吹垂锤",
        "chun": "春纯唇蠢", "chuo": "戳绰", "ci": "此次词辞磁刺",
        "cong": "从丛聪葱", "cou": "凑", "cu": "粗促醋簇",
        "cuan": "窜蹿", "cui": "催脆翠粹", "cun": "存村寸",
        "cuo": "错措搓",
        "da": "大打达答搭", "dai": "带代待戴贷袋", "dan": "但单担蛋淡弹",
        "dang": "当党档挡荡", "dao": "到道导倒刀岛盗", "de": "的得德",
        "dei": "得", "deng": "等登灯邓凳", "di": "地第低底弟递滴敌",
        "dian": "点店电典垫殿", "diao": "调掉吊钓雕", "die": "跌叠蝶",
        "ding": "定顶订钉盯", "diu": "丢", "dong": "东动懂冬洞冻",
        "dou": "都斗豆逗抖", "du": "读度独毒堵赌渡", "duan": "段断短端锻",
        "dui": "对队堆兑", "dun": "顿吨蹲盾", "duo": "多夺朵躲堕",
        "e": "饿额鹅恶俄", "ei": "诶", "en": "恩嗯",
        "er": "二而耳儿尔",
        "fa": "发法罚乏伐", "fan": "反饭翻范烦返泛", "fang": "方放房防访仿",
        "fei": "非飞费废肥肺", "fen": "分份粉纷愤奋", "feng": "风封丰峰锋逢",
        "fo": "佛", "fou": "否", "fu": "服福付父负富复附副妇浮符",
        "ga": "嘎尬", "gai": "该改盖概", "gan": "干敢感赶甘杆",
        "gang": "刚钢港岗纲", "gao": "高搞告稿糕", "ge": "个各格歌哥隔割",
        "gei": "给", "gen": "跟根", "geng": "更耕耿",
        "gong": "工公共功供攻宫", "gou": "够狗购构沟钩",
        "gu": "古股鼓故顾骨估", "gua": "挂瓜刮寡", "guai": "怪乖拐",
        "guan": "关管馆观官惯罐", "guang": "光广逛", "gui": "贵归规鬼柜桂",
        "gun": "滚棍", "guo": "过国果锅郭裹",
        "ha": "哈", "hai": "还海孩害", "han": "汉韩含汗喊寒函",
        "hang": "行航杭", "hao": "好号耗豪浩毫", "he": "和何合喝河核盒",
        "hei": "黑嘿", "hen": "很狠恨痕", "heng": "横衡恒",
        "hong": "红宏洪轰虹", "hou": "后候厚吼猴", "hu": "户护互湖虎糊忽壶",
        "hua": "话花华化划画滑", "huai": "坏怀淮", "huan": "换还欢环缓患幻",
        "huang": "黄皇荒慌晃谎", "hui": "会回汇惠辉灰挥悔毁",
        "hun": "婚混魂昏", "huo": "活火货获或惑祸",
        "ji": "机及几记级计急集技极鸡积激寄纪迹季寂",
        "jia": "家加价假甲架嫁嘉夹", "jian": "见件间建简检减键渐坚肩监",
        "jiang": "将讲江奖降酱姜僵", "jiao": "叫教交角脚较焦骄胶缴",
        "jie": "接结节姐解借介届杰洁截", "jin": "今进金近仅紧尽津斤禁",
        "jing": "经京精景静境镜警敬净径竟晶", "jiong": "窘炯",
        "jiu": "就九久酒救旧究纠舅", "ju": "据局举句具聚距巨拒剧菊",
        "juan": "卷捐倦绢", "jue": "决觉绝掘爵", "jun": "军均君俊菌峻",
        "ka": "卡咖喀", "kai": "开凯慨楷", "kan": "看刊砍坎堪",
        "kang": "康抗扛炕", "kao": "考靠烤拷", "ke": "可科客克课刻渴壳",
        "ken": "肯啃恳", "keng": "坑吭", "kong": "空孔控恐",
        "kou": "口扣寇抠", "ku": "库哭苦酷裤枯", "kua": "夸跨垮挎",
        "kuai": "快块筷", "kuan": "款宽", "kuang": "况狂框矿旷",
        "kui": "亏馈愧葵魁", "kun": "困昆捆", "kuo": "扩括阔廓",
        "la": "拉啦辣腊喇", "lai": "来赖莱", "lan": "蓝兰拦篮懒烂滥",
        "lang": "浪朗郎狼廊", "lao": "老劳牢捞姥", "le": "了乐勒",
        "lei": "类累雷泪垒磊", "leng": "冷愣棱", "li": "里力立利李理礼历离丽例粒莉黎",
        "lia": "俩", "lian": "连联脸练恋链廉莲", "liang": "两量亮良凉梁粮辆",
        "liao": "聊料了疗辽僚", "lie": "列烈猎裂劣", "lin": "林临邻淋琳磷",
        "ling": "零灵领另令龄铃凌", "liu": "六流留刘柳溜瘤",
        "long": "龙隆笼聋垄", "lou": "楼漏露搂陋", "lu": "路录陆卢露炉鲁鹿绿",
        "luan": "乱卵峦", "lue": "略掠", "lun": "论轮伦沦",
        "luo": "落罗络洛裸螺逻", "lv": "绿律旅虑吕滤",
        "ma": "吗妈马麻骂码玛", "mai": "买卖麦迈埋脉", "man": "满慢漫曼蛮馒",
        "mang": "忙盲芒茫", "mao": "毛猫冒帽茂矛贸", "me": "么",
        "mei": "没美每妹梅媒煤眉霉", "men": "们门闷", "meng": "梦蒙猛盟孟萌",
        "mi": "米迷密蜜秘觅谜", "mian": "面免棉绵眠勉缅",
        "miao": "秒妙苗描庙瞄", "mie": "灭蔑", "min": "民敏闽闵",
        "ming": "明名命鸣铭冥", "miu": "谬", "mo": "末莫模磨墨默摸膜魔陌",
        "mou": "某谋牟", "mu": "目母木幕慕墓牧穆",
        "na": "那拿哪纳娜钠", "nai": "奶耐乃奈", "nan": "南男难楠",
        "nang": "囊", "nao": "脑闹恼挠", "ne": "呢",
        "nei": "内哪", "nen": "嫩", "neng": "能",
        "ni": "你尼泥逆腻拟倪", "nian": "年念粘碾撵", "niang": "娘酿",
        "niao": "鸟尿袅", "nie": "捏涅聂孽", "nin": "您",
        "ning": "宁凝拧柠", "niu": "牛扭钮纽", "nong": "农弄浓脓",
        "nou": "耨", "nu": "怒努奴", "nuan": "暖", "nue": "虐疟",
        "nuo": "诺挪懦糯", "nv": "女",
        "ou": "欧偶呕鸥殴",
        "pa": "怕爬趴啪帕", "pai": "排牌派拍徘", "pan": "判盘盼攀潘畔",
        "pang": "旁胖庞膀", "pao": "跑泡炮抛袍咆", "pei": "配陪赔培佩裴",
        "pen": "喷盆", "peng": "碰朋鹏彭棚蓬膨", "pi": "批皮疲脾屁辟披劈啤",
        "pian": "片篇偏骗扁", "piao": "票飘漂瓢", "pie": "瞥撇",
        "pin": "品拼贫频聘", "ping": "平评瓶屏萍乒坪", "po": "破婆坡泼颇迫",
        "pou": "剖", "pu": "普铺扑蒲谱朴葡",
        "qi": "起其期七气器齐奇骑棋旗企启弃泣欺栖",
        "qia": "恰卡掐洽", "qian": "前钱千签浅欠牵潜谦迁铅",
        "qiang": "强抢墙枪腔羌", "qiao": "桥巧敲瞧悄俏乔鞘",
        "qie": "切且窃怯茄", "qin": "亲勤琴侵钦芹擒",
        "qing": "请情清青轻庆晴倾卿", "qiong": "穷琼穹",
        "qiu": "求秋球邱丘囚", "qu": "去取区曲趣驱屈渠躯",
        "quan": "全权泉圈劝券拳", "que": "却确缺雀瘸",
        "qun": "群裙",
        "ran": "然燃染冉", "rang": "让壤嚷攘", "rao": "绕扰饶",
        "re": "热惹", "ren": "人任认忍仁韧刃", "reng": "仍扔",
        "ri": "日", "rong": "容荣融绒蓉溶熔", "rou": "肉柔揉糅",
        "ru": "如入儒乳辱茹", "ruan": "软阮", "rui": "瑞锐睿蕊",
        "run": "润闰", "ruo": "若弱",
        "sa": "撒洒萨", "sai": "赛塞腮鳃", "san": "三散伞叁",
        "sang": "桑嗓丧", "sao": "扫嫂骚搔", "se": "色瑟涩",
        "sen": "森", "seng": "僧", "sha": "沙杀傻啥纱厦刹",
        "shai": "晒筛", "shan": "山善单闪扇衫珊删陕",
        "shang": "上商伤赏尚裳晌", "shao": "少绍烧稍哨勺邵",
        "she": "社设射舍蛇涉舌奢", "shei": "谁", "shen": "深身神审申伸慎沈肾",
        "sheng": "生声省胜升盛圣绳牲", "shi": "是时事十使市式试师实识史诗失石施湿尸",
        "shou": "手受首收售瘦守寿兽", "shu": "书数输属树熟术述舒束鼠薯叔殊",
        "shua": "刷耍", "shuai": "帅衰摔甩", "shuan": "栓拴涮",
        "shuang": "双爽霜", "shui": "水睡税谁", "shun": "顺瞬吮",
        "shuo": "说硕朔烁", "si": "四思死司丝似私寺撕斯肆",
        "song": "送松宋颂诵耸", "sou": "搜艘嗽擞", "su": "速诉苏素宿俗肃酥",
        "suan": "算酸蒜", "sui": "随岁碎虽遂髓穗", "sun": "孙损笋",
        "suo": "所索锁缩梭琐",
        "ta": "他她它塔踏塌榻", "tai": "太台态泰抬胎汰",
        "tan": "谈探坦叹滩摊贪坛弹", "tang": "堂唐糖躺汤烫倘塘",
        "tao": "套逃讨桃陶涛淘掏", "te": "特忒", "teng": "腾疼藤誊",
        "ti": "体提题替踢梯蹄啼", "tian": "天田甜填添舔恬",
        "tiao": "条跳调挑迢", "tie": "铁贴帖", "ting": "听停庭挺厅亭廷",
        "tong": "同通统痛童桶筒铜桐", "tou": "头投透偷",
        "tu": "图土突途涂徒吐兔秃", "tuan": "团湍", "tui": "推退腿褪颓",
        "tun": "吞屯臀囤", "tuo": "托脱拖妥拓驼陀",
        "wa": "哇挖娃袜蛙瓦", "wai": "外歪", "wan": "万完晚碗湾弯玩顽挽腕",
        "wang": "王网往忘望旺汪亡", "wei": "为位未维微威味围尾伟委危卫喂谓慰",
        "wen": "问文闻温稳吻纹蚊", "weng": "翁嗡瓮", "wo": "我握窝沃蜗卧",
        "wu": "五无物误屋舞武悟雾吾吴乌污伍",
        "xi": "西系喜习细希息洗席戏吸惜稀悉锡膝熄",
        "xia": "下夏虾瞎侠霞峡辖", "xian": "先线现县显险献限鲜闲贤弦陷仙",
        "xiang": "想向项相乡香像象享祥详翔巷", "xiao": "小笑校消效晓销萧宵孝啸",
        "xie": "写谢些鞋协斜卸泄械蟹歇", "xin": "新心信辛欣馨鑫薪芯",
        "xing": "行性形星兴幸醒型姓刑杏腥", "xiong": "熊胸雄凶匈",
        "xiu": "修秀休袖羞绣锈嗅", "xu": "需许续序虚绪徐蓄叙旭絮",
        "xuan": "选宣旋玄悬轩炫喧", "xue": "学雪血穴靴薛",
        "xun": "寻讯训迅询循巡勋熏",
        "ya": "呀压牙雅亚押芽涯鸭崖", "yan": "眼言严演验颜烟沿盐延研厌艳雁岩炎阎",
        "yang": "样阳洋杨养扬仰氧痒央", "yao": "要药摇邀腰遥咬耀姚瑶窑",
        "ye": "也业夜页野爷液叶耶咽椰", "yi": "一以已意医衣易议亿艺异宜移椅疑乙译毅遗逸",
        "yin": "因音引银印阴饮隐殷尹姻吟", "ying": "应英影迎营赢硬映鹰盈婴樱",
        "yo": "哟", "yong": "用永勇拥涌泳庸咏踊",
        "you": "有又由油游友优右幼忧邮悠诱佑幽",
        "yu": "于与语育玉遇余预雨鱼欲誉寓渔愉愚宇羽域喻郁",
        "yuan": "元原远员园愿源圆缘援袁怨渊", "yue": "月越约阅乐悦岳粤跃",
        "yun": "云运允晕韵孕匀耘",
        "za": "杂砸咋", "zai": "在再载灾栽宰", "zan": "咱赞攒暂簪",
        "zang": "脏藏葬赃", "zao": "早造遭燥枣灶澡躁凿",
        "ze": "则责择泽", "zei": "贼", "zen": "怎", "zeng": "增赠曾憎",
        "zha": "扎炸诈渣眨闸栅", "zhai": "摘宅窄债斋寨",
        "zhan": "站战展占沾粘斩盏栈", "zhang": "长张章账涨掌丈仗障",
        "zhao": "找照招朝赵兆罩召沼", "zhe": "这者折哲遮浙辙蔗",
        "zhen": "真镇针珍震振诊枕阵贞甄", "zheng": "正整证政争征郑挣蒸症睁",
        "zhi": "之只知直指至制质值职置志纸智支织止致治执植脂肢汁",
        "zhong": "中种重终钟众忠肿仲盅", "zhou": "周州洲粥皱骤宙轴咒舟",
        "zhu": "主住注助祝著猪竹筑珠株煮柱驻蛛铸",
        "zhua": "抓爪", "zhuai": "拽", "zhuan": "转专传赚砖撰",
        "zhuang": "装状壮庄撞妆桩", "zhui": "追坠缀锥赘",
        "zhun": "准谆", "zhuo": "桌着捉卓浊拙酌琢",
        "zi": "子自字资紫仔姿咨滋籽", "zong": "总宗综纵踪棕鬃",
        "zou": "走奏揍邹", "zu": "组足族祖租阻卒诅",
        "zuan": "钻攥纂", "zui": "最嘴罪醉", "zun": "尊遵樽",
        "zuo": "做作左坐座昨佐琢",
    ]

    /// 常用词（全拼 → 词），含门店高频词。
    static let words: [String: [String]] = [
        "rongyao": ["荣耀"], "shouji": ["手机"], "youhui": ["优惠"],
        "guobu": ["国补", "国家补贴"], "jiage": ["价格"], "mendian": ["门店"],
        "kehu": ["客户"], "weixin": ["微信"], "dianhua": ["电话"],
        "dizhi": ["地址"], "kucun": ["库存"], "xianhuo": ["现货"],
        "dingjin": ["定金"], "fenqi": ["分期"], "yijiu": ["以旧换新"],
        "baoxiu": ["保修"], "shouhou": ["售后"], "peijian": ["配件"],
        "chongdian": ["充电", "充电器"], "shujuxian": ["数据线"],
        "pingban": ["平板"], "diannao": ["电脑"], "erji": ["耳机"],
        "shouhuan": ["手环"], "shoubiao": ["手表"], "xiangji": ["相机"],
        "pingmu": ["屏幕"], "dianchi": ["电池"], "neicun": ["内存"],
        "cunchu": ["存储"], "xiangsu": ["像素"],
        "xuhang": ["续航"], "kuaichong": ["快充"], "wuxian": ["无线"],
        "nihao": ["你好"], "xiexie": ["谢谢"], "zaima": ["在吗"],
        "meiwenti": ["没问题"], "keyi": ["可以"], "hao": ["好"],
        "haode": ["好的"], "mashang": ["马上"], "shaodeng": ["稍等"],
        "jintian": ["今天"], "mingtian": ["明天"], "zuotian": ["昨天"],
        "xianzai": ["现在"], "shijian": ["时间"], "shenme": ["什么"],
        "zenme": ["怎么"], "weishenme": ["为什么"], "duoshao": ["多少"],
        "duojiu": ["多久"], "nali": ["哪里"], "zheli": ["这里"],
        "women": ["我们"], "nimen": ["你们"],
        "tamen": ["他们"], "ziji": ["自己"], "dajia": ["大家"],
        "pengyou": ["朋友"], "laoshi": ["老师"], "xiansheng": ["先生"],
        "nvshi": ["女士"], "meinv": ["美女"], "shuaige": ["帅哥"],
        "gongzuo": ["工作"], "shangban": ["上班"], "xiaban": ["下班"],
        "huijia": ["回家"], "chifan": ["吃饭"], "shuijiao": ["睡觉"],
        "qichuang": ["起床"], "chumen": ["出门"], "daole": ["到了"],
        "zou": ["走"], "lai": ["来"], "qu": ["去"], "kan": ["看"],
        "ting": ["听"], "shuo": ["说"], "xiang": ["想"], "zhidao": ["知道"],
        "xihuan": ["喜欢"], "gaoxing": ["高兴"], "kaixin": ["开心"],
        "shengqi": ["生气"], "leisi": ["累死"], "mang": ["忙"],
        "youshi": ["有事"], "meishi": ["没事"], "fangxin": ["放心"],
        "zhuyi": ["注意"], "xiaoxin": ["小心"], "anquan": ["安全"],
        "jiankang": ["健康"], "shenti": ["身体"], "yiyuan": ["医院"],
        "yisheng": ["医生"], "xuexiao": ["学校"], "xuesheng": ["学生"],
        "jiaoshi": ["教师"], "gongsi": ["公司"], "laoban": ["老板"],
        "tongshi": ["同事"], "lingdao": ["领导"], "huiyi": ["会议"],
        "baogao": ["报告"], "ziliao": ["资料"], "wenjian": ["文件"],
        "tupian": ["图片"], "shipin": ["视频"], "yinyue": ["音乐"],
        "youxi": ["游戏"], "dianying": ["电影"], "dianshi": ["电视"],
        "xinwen": ["新闻"], "tianqi": ["天气"], "xiayu": ["下雨"],
        "xiaxue": ["下雪"], "taiyang": ["太阳"], "yueliang": ["月亮"],
        "xingxing": ["星星"], "shuidian": ["水电"], "meiqi": ["煤气"],
        "fangzu": ["房租"], "gongzi": ["工资"], "jiangjin": ["奖金"],
        "yinhang": ["银行"], "zhifubao": ["支付宝"], "hongbao": ["红包"],
        "zhuanzhang": ["转账"], "shoukuan": ["收款"], "fukuan": ["付款"],
        "tuikuan": ["退款"], "fapiao": ["发票"], "shouju": ["收据"],
        "hetong": ["合同"], "qianming": ["签名"], "yinzhang": ["印章"],
        "shenfenzheng": ["身份证"], "huzhao": ["护照"], "jiashizheng": ["驾驶证"],
        "huoche": ["火车"], "feiji": ["飞机"], "qiche": ["汽车"],
        "ditie": ["地铁"], "gongjiao": ["公交"], "dache": ["打车"],
        "jichang": ["机场"], "chezhan": ["车站"], "lvdian": ["酒店"],
        "jiudian": ["酒店"], "canting": ["餐厅"], "chaoshi": ["超市"],
        "shichang": ["市场"], "zuijin": ["最近"], "yihou": ["以后"], "yiqian": ["以前"], "gangcai": ["刚才"], "yihui": ["一会"],
        "yixia": ["一下"], "yidian": ["一点"], "yixie": ["一些"],
        "suoyou": ["所有"], "suoyi": ["所以"], "yinwei": ["因为"],
        "danshi": ["但是"], "ruguo": ["如果"], "huozhe": ["或者"],
        "haishi": ["还是"], "erqie": ["而且"], "buguo": ["不过"],
        "ranhou": ["然后"], "jiezhe": ["接着"], "zuizhong": ["最终"],
        "shouxian": ["首先"], "qici": ["其次"], "zuihou": ["最后"],
        "yiding": ["一定"], "keneng": ["可能"], "yinggai": ["应该"],
        "bixu": ["必须"], "xuyao": ["需要"], "yaoqiu": ["要求"],
        "xiwang": ["希望"], "jihua": ["计划"], "anpai": ["安排"],
        "zhunbei": ["准备"], "kaishi": ["开始"], "jieshu": ["结束"],
        "wancheng": ["完成"], "jixu": ["继续"], "tingzhi": ["停止"],
        "quxiao": ["取消"], "queding": ["确定"], "fouze": ["否则"],
    ]

    /// 英文联想词（前缀匹配）。
    static let englishWords: [String] = [
        "the", "and", "you", "that", "with", "have", "this",
        "will", "your", "from", "they", "know", "want", "been",
        "good", "much", "some", "time", "very", "when", "come",
        "here", "just", "like", "long", "make", "many", "more",
        "only", "over", "such", "take", "than", "them", "well",
        "were", "hello", "thanks", "thank", "please", "sorry",
        "yes", "okay", "today", "tomorrow", "morning", "night",
        "phone", "price", "honor", "store", "good", "great",
        "love", "happy", "birthday", "welcome", "bye",
        "about", "after", "again", "also", "because",
        "before", "being", "below", "between", "both",
        "business", "buy", "call", "can", "change",
        "check", "china", "chinese", "city", "close",
        "color", "company", "computer", "could", "country",
        "customer", "day", "delivery", "different", "discount",
        "do", "does", "done", "down", "each", "early",
        "easy", "even", "every", "example", "family",
        "fast", "feel", "find", "first", "for", "free",
        "friend", "full", "get", "give", "go", "going",
        "got", "group", "help", "home", "how", "however",
        "important", "in", "information", "into", "is",
        "it", "just", "keep", "kind", "last", "later",
        "leave", "left", "let", "life", "little", "look",
        "looking", "made", "make", "man", "market",
        "may", "me", "mean", "message", "might", "money",
        "month", "more", "morning", "most", "much", "must",
        "my", "name", "need", "never", "new", "next",
        "night", "no", "not", "now", "number", "of",
        "off", "offer", "office", "often", "old", "on",
        "one", "online", "only", "open", "order", "other",
        "our", "out", "over", "own", "part", "pay",
        "payment", "people", "phone", "photo", "place",
        "please", "point", "price", "problem", "product",
        "program", "public", "put", "quality", "question",
        "quick", "really", "receive", "right", "room",
        "same", "say", "school", "see", "sell", "send",
        "service", "set", "she", "should", "show", "small",
        "so", "some", "something", "soon", "sorry", "still",
        "stock", "store", "such", "support", "sure",
        "system", "take", "talk", "tell", "than", "thank",
        "thanks", "that", "the", "their", "them", "then",
        "there", "these", "they", "thing", "think", "this",
        "those", "though", "thought", "three", "through",
        "time", "to", "today", "together", "tomorrow",
        "too", "try", "turn", "two", "under", "until",
        "up", "us", "use", "very", "video", "wait",
        "want", "was", "way", "we", "week", "welcome",
        "well", "were", "what", "when", "where", "which",
        "while", "who", "why", "will", "with", "without",
        "woman", "work", "world", "would", "write", "year",
        "yes", "yet", "you", "young", "your", "address",
        "apple", "battery", "camera", "charge", "charger",
        "delivery", "discount", "display", "honor", "memory",
        "model", "screen", "shipping", "storage", "warranty",
        "wechat", "wifi", "hello", "great", "happy",
        "beautiful", "careful", "cheaper", "expensive",
        "original", "perfect", "popular", "powerful",
        "receive", "remember", "special", "useful",
    ]

    static let englishWordSet: Set<String> =
        Set(englishWords)

    /// 按笔画数找字（手写面板候选，常用字子集）。
    static let byStrokeCount: [Int: String] = [
        1: "一乙",
        2: "二十人入八九力刀又了乃",
        3: "三上下大小山川千女马飞习亿",
        4: "王天中五六月日水火木手毛长",
        5: "生正电白田目四石龙平出东乐",
        6: "年有在地行老米西光同全会多",
        7: "我来里时没说走车进还远运连",
        8: "国金明知和法学实定点画直单",
        9: "前重面要看美星是音南点活客",
        10: "高家真原爱党海容通能消部",
        11: "理第常做商望深清情接强雪",
        12: "最道喜短程湖就登黑智然超",
        13: "新想意感路福蓝群数照解话",
        14: "歌管需精荣端算疑慢模端",
        15: "德影横题靠增播暴潮鞋颜",
        16: "器醒整融糖激避壁输耀",
        17: "繁赢戴霞霜覆藏爵嚎",
        18: "翻疆覆藤鹰",
        19: "疆攀爆",
        20: "耀魔警",
    ]

    /// 拼音候选：composition 为小写字母串。
    static func candidates(for composition: String) -> [String] {
        let key = composition.lowercased()
        guard !key.isEmpty else { return [] }
        var result: [String] = []
        func add(_ s: String) {
            if !result.contains(s) { result.append(s) }
        }
        // 常用词（全拼精确 + 前缀）。
        for w in words[key] ?? [] { add(w) }
        if key.count >= 3 {
            for (k, ws) in words where k.hasPrefix(key) && k != key {
                for w in ws { add(w) }
                if result.count >= 12 { break }
            }
        }
        // 单字精确音节。
        if let chars = syllables[key] {
            for c in chars { add(String(c)) }
        }
        // 双音节拼接（nihao 类已由词表覆盖，这里兜底组合）。
        if result.count < 8 && key.count >= 4 {
            for split in 2..<(key.count) {
                let a = String(key.prefix(split))
                let b = String(key.dropFirst(split))
                if let ca = syllables[a], let cb = syllables[b] {
                    for x in ca.prefix(3) {
                        for y in cb.prefix(2) {
                            add(String(x) + String(y))
                        }
                    }
                    break
                }
            }
        }
        // 前缀音节首选字（输入中途的联想）。
        if syllables[key] == nil && key.count >= 2 {
            for (k, chars) in syllables where k.hasPrefix(key) {
                if let first = chars.first { add(String(first)) }
                if result.count >= 16 { break }
            }
        }
        return Array(result.prefix(24))
    }

    static func englishCandidates(for prefix: String) -> [String] {
        let key = prefix.lowercased()
        guard key.count >= 2 else { return [] }
        var seen = Set<String>()
        return englishWords.filter {
            $0.hasPrefix(key) && $0 != key && seen.insert($0).inserted
        }.prefix(8).map { $0 }
    }

    /// 九宫格（T9）候选：digits 为 2-9 数字串，按拼音
    /// 字母的电话键编码匹配词库。顺序：常用词精确 →
    /// 单字音节精确 → 常用词前缀 → 音节前缀首选字。
    /// 例：64426 → 你好（nihao）；26 → 啊/安/把…类音节。
    static func t9Candidates(for digits: String) -> [String] {
        let key = digits.filter { ("2"..."9").contains($0) }
        guard !key.isEmpty else { return [] }
        func encode(_ pinyin: String) -> String {
            var out = ""
            for ch in pinyin {
                switch ch {
                case "a", "b", "c": out += "2"
                case "d", "e", "f": out += "3"
                case "g", "h", "i": out += "4"
                case "j", "k", "l": out += "5"
                case "m", "n", "o": out += "6"
                case "p", "q", "r", "s": out += "7"
                case "t", "u", "v": out += "8"
                case "w", "x", "y", "z": out += "9"
                default: break
                }
            }
            return out
        }
        var result: [String] = []
        func add(_ s: String) {
            if !result.contains(s) { result.append(s) }
        }
        // 常用词精确匹配（整词拼音编码 == 数字串）。
        for (pinyin, ws) in words.sorted(by: { $0.key < $1.key })
        where encode(pinyin) == key {
            for w in ws { add(w) }
        }
        // 单字音节精确匹配。
        for (pinyin, chars) in syllables.sorted(by: { $0.key < $1.key })
        where encode(pinyin) == key {
            for c in chars { add(String(c)) }
            if result.count >= 24 { break }
        }
        // 常用词前缀（还没打完的联想）。
        if key.count >= 3 {
            for (pinyin, ws) in words.sorted(by: { $0.key < $1.key })
            where encode(pinyin).hasPrefix(key)
                && encode(pinyin) != key {
                for w in ws { add(w) }
                if result.count >= 24 { break }
            }
        }
        // 音节前缀首选字（打字中途兜底有候选）。
        if result.count < 12 {
            for (pinyin, chars) in syllables.sorted(by: { $0.key < $1.key })
            where encode(pinyin).hasPrefix(key)
                && encode(pinyin) != key {
                if let first = chars.first {
                    add(String(first))
                }
                if result.count >= 24 { break }
            }
        }
        return Array(result.prefix(24))
    }
}
