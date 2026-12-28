import Foundation

/// Where the user is in the jobs: which stage, which of its jobs, which page of them and which job. The page asks for `query` and
/// hands over what it gets.
public struct JobBrowser: Sendable {
    /// nil while no circle is open.
    public private(set) var stage: JobStage?
    public private(set) var list = JobList.all
    public var search = "" { didSet { if search != oldValue { goToTop() } } }
    public var remote: Bool? { didSet { if remote != oldValue { goToTop() } } }
    /// What the user has to do. It only means something for applications that need attention.
    public var attention: Attention? { didSet { if attention != oldValue { goToTop() } } }
    /// Without a column to sort by, the best matches come first.
    public private(set) var sort = JobSort.best
    public private(set) var isDescending = false
    /// How many fit in the window.
    public private(set) var rows = 20
    /// The first job on the page. It's not a page number, so that a window of another size stays at the same jobs.
    private var position = 0
    private var page: JobPage?
    private var pickedID: Int64?
    /// The user stepped onto a page that isn't here yet, to its first or last job.
    private var enters: Edge?
    private enum Edge { case first, last }

    public init() {}

    public var query: JobQuery {
        var query = JobQuery(list)
        (query.search, query.remote, query.sort, query.descending, query.stage) = (search, remote, sort, isDescending, stage)
        query.attention = attention
        // One more than fits, to know which job slides in when the last one is decided.
        (query.limit, query.offset) = (rows + 1, pageNumber * rows)
        return query
    }

    /// nil until the first page is here.
    public var jobs: [Job]? { page.map { Array($0.items.prefix(rows)) } }
    public var current: Job? { page?.items.first { $0.id == pickedID } ?? page?.items.first }
    public var total: Int { page?.total ?? 0 }
    /// Counted from 0.
    public var pageNumber: Int { position / rows }
    public var pageCount: Int { max(1, (total + rows - 1) / rows) }

    public mutating func show(_ new: JobPage) {
        page = new
        // The last page can empty out while the user decides on its jobs.
        if position > 0, position >= new.total { position = max(0, new.total - 1) }
        guard let edge = enters, new.offset == pageNumber * rows else { return }
        enters = nil
        pickedID = edge == .first ? new.items.first?.id : new.items.prefix(rows).last?.id
    }

    public mutating func fit(rows new: Int) { rows = min(max(new, 1), 199) }

    /// Opens a stage with all of its jobs, or closes the one that's open.
    public mutating func open(_ stage: JobStage?) {
        (self.stage, list, attention) = (stage, .all, nil)
        if sort == .progress, stage?.isUnderway != true { (sort, isDescending) = (.best, false) }
        goToTop()
    }

    /// Shows only the jobs of the stage that are on this list too.
    public mutating func narrow(to list: JobList) {
        self.list = list
        goToTop()
    }

    /// A third time on the same column goes back to the best matches first. Pay, dates and fit start from the highest, newest and best.
    public mutating func sort(by column: JobSort) {
        let startsDown = [.pay, .posted, .fit].contains(column)
        if sort != column {
            (sort, isDescending) = (column, startsDown)
        } else if isDescending == startsDown {
            isDescending.toggle()
        } else {
            (sort, isDescending) = (.best, false)
        }
        goToTop()
    }

    public mutating func pick(_ id: Int64) { (pickedID, enters) = (id, nil) }

    public mutating func turnPage(_ by: Int) {
        let next = pageNumber + by
        guard (0..<pageCount).contains(next) else { return }
        (position, enters) = (next * rows, .first)
    }

    public mutating func step(_ by: Int) {
        // Until the new page is here, there is nothing to step through.
        guard let page, let current, page.offset == pageNumber * rows, let index = page.items.firstIndex(of: current) else { return }
        let next = index + by
        if next < 0 {
            guard pageNumber > 0 else { return }
            turnPage(-1)
            enters = .last
        } else if next >= rows {
            turnPage(1)
        } else if next < page.items.count {
            pickedID = page.items[next].id
        }
    }

    /// Call it when a job is about to leave the list. If it's the open one, the one below opens.
    public mutating func leave(_ id: Int64) {
        guard let items = page?.items, let open = current?.id, let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard open == id else { pickedID = open; return }
        pickedID = index + 1 < items.count ? items[index + 1].id : index > 0 ? items[index - 1].id : nil
    }

    private mutating func goToTop() { (position, pickedID, enters) = (0, nil, nil) }
}
