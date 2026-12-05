import Foundation

// MARK: - Localized Chinese & English UI Terminology Registry (100% Local-First · Zero Cloud / Zero Paywall)

public enum MarginMN4Strings {

    // MARK: - 1. Main Library Window (`主库窗口`)
    public enum Library {
        public static let studySection = "阅读和学习"
        public static let reviewSection = "复习"
        public static let documents = "文档"
        public static let sidebarDocuments = "文档"
        public static let documentsEN = "Documents"
        public static let mindMapStudy = "学习集"
        public static let sidebarMindMap = "学习集"
        public static let mindMapStudyEN = "Study Sets"
        public static let reviewDecks = "复习卡片组"
        public static let sidebarReview = "复习卡片组"
        public static let sidebarReviewShort = "复习"
        public static let reviewDecksEN = "Review"

        public static let foldersSection = "文件夹"
        public static let tagsSection = "标签"
        public static let categoriesSection = "文件夹"
        public static let trash = "回收站"
        public static let emptyTrash = "清空回收站"
        public static let guide = "引导"
        public static let quickGuide = "快捷键与引导"
        public static let settings = "设置"

        public static let importMenu = "导入"
        public static let newMenu = "新建"
        public static let newFolder = "新建文件夹"
        public static let newMindMapNotebook = "新建学习集"
        public static let newReviewDeck = "新建复习卡片组"
        public static let importMarginNotes = "导入学习集备份 (.marginnotes / .marginpkg)…"
        public static let openSampleGuide = "打开本地入门实验学习集"
        public static let searchPlaceholder = "搜索文档、脑图与卡片"
        public static let multiSelect = "选择"
        public static let batchSelectDone = "完成"
        public static let emptyDocumentsHint = "导入文档，阅读摘录，切换脑图组织笔记"

        public static func foldersGroupHeader(_ count: Int) -> String {
            "文件夹 · \(count)"
        }

        public static func allDocumentsGroupHeader(_ count: Int) -> String {
            "全部 · \(count) 个文档"
        }

        public static func allStudySetsGroupHeader(_ count: Int) -> String {
            "全部 · \(count) 个学习集"
        }
    }

    // MARK: - 2. Study Workspace Unified Top Bar (`学习集一体式顶栏`)
    public enum StudyBar {
        public static let backToLibrary = "返回主库"
        /// MN4 signature center 3-segment switcher: `文档 | 脑图 | 复习`
        public static let segmentMindMap = "脑图"
        public static let segmentReview = "复习"
        public static let segmentDocument = "文档"
        public static let segmentOutline = "大纲"

        public static let undo = "撤销"
        public static let redo = "重做"
        public static let excerptAndInkToolbox = "摘录与手写工具栏"
        public static let searchInWorkspace = "搜索全文、OCR 与脑图卡片 (⌘K)"
        public static let outlineToggle = "大纲视图"
        public static let splitLayout = "分屏与对照视图"
        public static let uiThemeAppearance = "界面模板与阅读外观"
        public static let exportNotebook = "导出脑图、大纲与复习卡片"
        public static let cardInspector = "卡片编辑器"
    }

    // MARK: - 3. Reader & Excerpt Floating Capsule (`文档阅读与划词胶囊条`)
    public enum ExcerptBar {
        public static let excerpt = "摘录"
        public static let addToMindMap = "加入脑图"
        public static let mergeIntoCard = "合并"
        public static let setAsTitle = "设为标题"
        public static let addComment = "添加批注"
        public static let clozeEmphasis = "划重点/填空"
        public static let copyText = "复制"
        public static let visionOCR = "离线 OCR"
        public static let imageExcerpt = "截图摘录"
        public static let goToNode = "转到卡片"
        public static let goToSource = "回源"
        public static let removeHighlight = "删除摘录"
        public static let moreColors = "更多颜色"
        public static let recallMaskOnDoc = "遮挡文档上的荧光笔"
        public static let recallMaskOnCard = "遮挡卡片上的荧光笔"
        public static let autoAddMindMapOn = "自动添加新摘录到脑图：打开"
        public static let autoAddMindMapOff = "自动添加新摘录到脑图：关闭"
    }

    // MARK: - 4. MindMap, Outline & Card Inspector (`脑图、大纲与卡片详情`)
    public enum MindMap {
        public static let addChildCard = "成为子卡片"
        public static let addSiblingCard = "新建同级卡片"
        public static let mergeCards = "合并卡片"
        public static let unmergeHighlights = "解除合并"
        public static let focusBranch = "聚焦分支"
        public static let exitFocusBranch = "退出焦点"
        public static let childMindMap = "子脑图"
        public static let convertToChildMindMap = "转化成子脑图"
        public static let returnParentMindMap = "返回上级脑图"
        public static let summaryFrame = "脑图框"
        public static let crossLink = "关联连线"
        public static let collapseSubtree = "折叠分支"
        public static let expandSubtree = "展开分支"
        public static let addToReview = "添加到复习"
        public static let deleteCard = "删除卡片"
        public static let fitToScreen = "居中适配画布"

        public static let layoutClassicTree = "经典脑图"
        public static let layoutFramework = "框架模式"
        public static let layoutBalancedDown = "组织架构树"
        public static let layoutRadial = "发散导图"
        public static let layoutFreeform = "自由排布"
    }

    // MARK: - 5. Flashcard Review (`复习卡片组` — Official MN4 Localizable.strings: `重复 / 难 / 良好 / 易`)
    public enum Review {
        public static let cantRecall = "想不起来？"
        public static let revealAnswer = "显示答案"
        public static let rateAgain = "重复"
        public static let rateHard = "难"
        public static let rateGood = "良好"
        public static let rateEasy = "易"
        public static let documentContext = "文档上下文"
        public static let mindMapContext = "选中卡片的脑图上下文"
        public static let cardSourcePrefix = "卡片来自: "
        public static let dueBadgeSuffix = "待复习"
    }

    // MARK: - 6. UI Themes (`界面模板`)
    public enum Theme {
        public static let sectionTitle = "界面模板"
        public static let light = "白色"
        public static let dark = "暗黑"
        public static let gray = "灰色"
        public static let sepia = "棕褐色"
        public static let green = "绿色"
        public static let darkImageColorCorrection = "暗黑模式下图片颜色校正"
        public static let smartCropMargins = "智能裁边切除页边多余留白"
    }
}

// MARK: - Canonical MN4 Display Extensions on MarginCore Domain Enums

public extension WorkspaceMode {
    /// Exact MN4 left-sidebar & header label (`文档` / `学习集` / `复习卡片组`)
    var mn4SidebarTitle: String {
        switch self {
        case .documents: return MarginMN4Strings.Library.documents
        case .studySets: return MarginMN4Strings.Library.mindMapStudy
        case .review: return MarginMN4Strings.Library.reviewDecks
        }
    }

    var mn4EnglishTitle: String {
        switch self {
        case .documents: return MarginMN4Strings.Library.documentsEN
        case .studySets: return MarginMN4Strings.Library.mindMapStudyEN
        case .review: return MarginMN4Strings.Library.reviewDecksEN
        }
    }

    var mn4SymbolName: String {
        switch self {
        case .documents: return "books.vertical"
        case .studySets: return "book.closed"
        case .review: return "rectangle.on.rectangle.angled"
        }
    }
}

public extension ThemePreset {
    /// Single canonical ordering for every theme picker across Reader, Library, Study, and Review.
    static let canonicalPickerOrder: [ThemePreset] = [
        .lightWhite,
        .warmParchment,
        .softGray,
        .darkBlack,
        .eyeCareGreen,
    ]

    /// Canonical short Chinese theme name shared by every picker (`白色` / `棕褐色` / `灰色` / `暗黑` / `绿色`).
    var canonicalShortTitle: String { mn4ShortTitle }

    /// Exact MN4 `Localizable.strings` UI Theme label (`白色` / `暗黑` / `灰色` / `棕褐色` / `绿色`)
    var mn4ShortTitle: String {
        switch self {
        case .lightWhite: return MarginMN4Strings.Theme.light
        case .darkBlack: return MarginMN4Strings.Theme.dark
        case .softGray: return MarginMN4Strings.Theme.gray
        case .warmParchment: return MarginMN4Strings.Theme.sepia
        case .eyeCareGreen: return MarginMN4Strings.Theme.green
        }
    }

    var mn4EnglishShortTitle: String {
        switch self {
        case .lightWhite: return "Light"
        case .darkBlack: return "Dark"
        case .softGray: return "Gray"
        case .warmParchment: return "Sepia"
        case .eyeCareGreen: return "Green"
        }
    }
}

public extension SplitOrientation {
    var mn4ShortTitle: String {
        switch self {
        case .leftMapRightDoc: return "左脑图 · 右文档（经典）"
        case .leftDocRightMap: return "左文档 · 右脑图"
        case .topDocBottomMap: return "上文档 · 下脑图"
        case .topMapBottomDoc: return "上脑图 · 下文档"
        }
    }
}

public extension MarginWorkspaceStore {
    @MainActor
    func setReviewAlgorithm(_ algorithm: ReviewAlgorithm) {
        self.reviewAlgorithm = algorithm
    }

    @MainActor
    @discardableResult
    func createStudySet(title: String, openImmediately: Bool = true) -> StudySet {
        createStudySet(
            title: title,
            documentIDs: [],
            folderID: selectedFolderID,
            openImmediately: openImmediately
        )
    }
}
