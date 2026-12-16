import XCTest
@testable import TimeTrackerCore

final class HubstaffTests: XCTestCase {
    func testProjectsFromFlatJSON() {
        let out = """
        {"projects":[{"id":101,"name":"Website","organization_id":7,"organization_name":"Acme"},
                     {"id":"102","name":"Support","organization_id":7,"organization_name":"Acme"}]}
        """
        XCTAssertEqual(HubstaffOutput.projects(from: out), [
            HubstaffProject(id: 101, name: "Website", organizationName: "Acme"),
            HubstaffProject(id: 102, name: "Support", organizationName: "Acme"),
        ])
    }

    func testProjectsNestedUnderOrganizations() {
        let out = """
        Some log line
        [{"id":7,"name":"Acme","projects":[{"id":101,"name":"Website"}]}]
        """
        XCTAssertEqual(HubstaffOutput.projects(from: out),
                       [HubstaffProject(id: 101, name: "Website", organizationName: "Acme")])
    }

    func testProjectsFromColumns() {
        let out = "101\tWebsite\t7\tAcme\n102 | Support | 7 | Acme\n\n103  Internal tools\nID NAME\n"
        XCTAssertEqual(HubstaffOutput.projects(from: out), [
            HubstaffProject(id: 101, name: "Website", organizationName: "Acme"),
            HubstaffProject(id: 102, name: "Support", organizationName: "Acme"),
            HubstaffProject(id: 103, name: "Internal tools"),
        ])
    }

    func testStatus() {
        let out = #"{"active_project":{"id":101,"name":"Website","tracked_today":"1:02:03"},"tracking":true}"#
        XCTAssertEqual(HubstaffOutput.status(from: out),
                       HubstaffStatus(tracking: true, projectID: 101, projectName: "Website"))
        XCTAssertEqual(HubstaffOutput.status(from: #"{"tracking":false}"#), HubstaffStatus(tracking: false))
        XCTAssertNil(HubstaffOutput.status(from: "not running"))
    }

    func testReconcilerOnlyActsOnChanges() {
        var r = HubstaffReconciler()
        XCTAssertNil(r.command(for: nil))                       // nothing linked running
        XCTAssertEqual(r.command(for: 101), .start(projectID: 101))
        XCTAssertNil(r.command(for: 101))                       // still the same
        XCTAssertEqual(r.command(for: 102), .start(projectID: 102)) // switch
        XCTAssertEqual(r.command(for: nil), .stop)              // pause / unlinked
        XCTAssertNil(r.command(for: nil))
    }
}
