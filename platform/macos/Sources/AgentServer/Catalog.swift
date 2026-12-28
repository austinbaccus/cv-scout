import CVScoutCore
import Foundation
import MCP

/// What agents are told: the tools with their arguments, and what the server is for.
///
/// It comes from `shared/mcp.json`, which every native app reads. An agent finds the same tools in the portable version, except those for screening.
struct Catalog: Decodable {
    let instructions: String
    let tools: [Tool]

    init(_ file: URL) throws {
        self = try JSONDecoder().decode(Catalog.self, from: Data(wording(String(contentsOf: file, encoding: .utf8)).utf8))
        guard Set(tools.map(\.name)) == Set(ToolName.allCases.map(\.rawValue)) else {
            throw Problem.invalid("The list of tools doesn't fit this version of CV Scout")
        }
    }
}

/// The portable version is a website, and this isn't.
func wording(_ text: String) -> String {
    text.replacing("the website's", with: "CV Scout's").replacing("on the website", with: "in CV Scout")
        .replacing("the website", with: "CV Scout").replacing("The website", with: "CV Scout")
}

/// For agents that were connected before the app got its new name.
let oldName = "This MCP server is `cv-scout`. If you know it as `career-blops`, that is the same one under its old name.\n\n"

enum ToolName: String, CaseIterable {
    case getInstructions = "get_instructions"
    case listSources = "list_sources"
    case startFinder = "start_finder"
    case finderProgress = "finder_progress"
    case listSourcesToBrowse = "list_sources_to_browse"
    case addSource = "add_source"
    case changeSource = "change_source"
    case finishSource = "finish_source"
    case findKnownURLs = "find_known_urls"
    case saveJobs = "save_jobs"
    case listJobs = "list_jobs"
    case getJob = "get_job"
    case judgeJob = "judge_job"
    case listJobsNeeding = "list_jobs_needing"
    case rateJob = "rate_job"
    case saveResume = "save_resume"
    case checkResume = "check_resume"
    case getResumeFile = "get_resume_file"
    case getResumeToScreen = "get_resume_to_screen"
    case saveScreening = "save_screening"
    case getSavedAnswers = "get_saved_answers"
    case savePreparedApplication = "save_prepared_application"
    case getPreparedApplication = "get_prepared_application"
    case startSubmission = "start_submission"
    case getSiteAccount = "get_site_account"
    case saveSiteAccount = "save_site_account"
    case finishSubmission = "finish_submission"
    case listApplications = "list_applications"
    case recordApplication = "record_application"
    case updateApplication = "update_application"
    case getStats = "get_stats"
    case getProfile = "get_profile"
    case saveProfile = "save_profile"
    case listDocuments = "list_documents"
    case readDocument = "read_document"
    case editDocument = "edit_document"
    case saveDocument = "save_document"
    case listDocumentVersions = "list_document_versions"
    case listResumes = "list_resumes"
    case readResume = "read_resume"
}
