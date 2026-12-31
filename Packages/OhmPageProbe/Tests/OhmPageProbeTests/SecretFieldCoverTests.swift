#if canImport(WebKit) && canImport(AppKit)
    import AppKit
    import Testing

    @testable import OhmPageProbe

    /// A picture of a checkout never shows a card number, a security code or a password, wherever the page keeps them.
    @Suite("Secret field cover", .serialized, .timeLimit(.minutes(1)))
    @MainActor
    struct SecretFieldCoverTests {
        private static let checkout = """
            <style>body { margin: 0 } div, input, iframe, pay-field { position: absolute; left: 20px; width: 200px; height: 20px; border: 0; padding: 0 }</style>
            <input style="top: 0" name="email" value="person@example.com">
            <input style="top: 50px" autocomplete="cc-number" value="4242 4242 4242 4242">
            <input style="top: 100px" aria-label="CVV" value="123">
            <input style="top: 150px" type="password" value="hunter2">
            <input style="top: 200px" name="anything" value="4242424242424242">
            <div style="top: 250px">Paying with <b>4242 4242</b> <b>4242 4242</b></div>
            <iframe style="top: 300px" srcdoc="<style>*{margin:0;border:0;padding:0}</style><input name=cardnumber value=4242 style='width:100px;height:10px'>"></iframe>
            <iframe style="top: 350px" sandbox srcdoc="<input>" title="Secure card number"></iframe>
            <pay-field style="top: 400px"></pay-field>
            <input style="top: 450px" name="cc-csc" value="">
            <div style="top: 500px">Order 1234 5678 9012 3456, total $12.00</div>
            <script>
              document.querySelector('pay-field').attachShadow({ mode: 'open' }).innerHTML =
                '<input name="securityCode" value="999" style="width: 80px; height: 20px; border: 0; padding: 0">';
            </script>
            """

        @Test("Every secret is covered, and nothing else")
        func covers() async throws {
            let page = try await WatchedPage(html: Self.checkout)
            let cover = try #require(SecretFieldCover(answer: try await page.agent(SecretFieldCover.script) as? String))
            let tops = Set(cover.boxes.map { ($0[1] / 50).rounded() * 50 })
            #expect(tops == [50, 100, 150, 200, 250, 300, 350, 400])
            #expect(try await page.log().isEmpty)
            #expect(SecretFieldCover(answer: nil) == nil)
        }

        @Test("A person signing in sees their password's dots and one-time code, and still no card")
        func showsSignIn() async throws {
            let page = try await WatchedPage(
                html: Self.checkout + """
                    <input style="top: 550px" autocomplete="one-time-code" aria-label="Verification code" value="123456">
                    <input style="top: 600px" type="password" name="cvc" value="123">
                    <input style="top: 650px" type="text" autocomplete="current-password" value="hunter2">
                    <input style="top: 700px" type="text" name="user_password" value="hunter2">
                    """)
            func tops(_ audience: SecretFieldCover.Audience) async throws -> Set<Double> {
                let cover = try #require(SecretFieldCover(answer: try await page.agent(audience.script) as? String))
                return Set(cover.boxes.map { ($0[1] / 50).rounded() * 50 })
            }
            let covered: Set<Double> = [50, 100, 150, 200, 250, 300, 350, 400, 550, 600, 650, 700]
            #expect(try await tops(.anyone) == covered)
            // Only the masked password and one-time code can show. Plaintext passwords stay covered.
            #expect(try await tops(.personSigningIn) == covered.subtracting([150, 550]))
        }

        @Test("A picture's covers follow its size, and reach under a toolbar the page sits behind")
        func scales() throws {
            let cover = try #require(
                SecretFieldCover(answer: #"{"width":100,"height":50,"boxes":[[10,10,20,5],[10,900,20,5]]}"#))
            #expect(cover.covers(in: CGSize(width: 200, height: 100)) == [CGRect(x: 18, y: 18, width: 44, height: 14)])
            #expect(cover.covers(in: CGSize(width: 200, height: 130)) == [CGRect(x: 18, y: 18, width: 44, height: 44)])
            // In a picture of the whole page, however far it is scrolled, one out of view is covered too.
            #expect(cover.boxes(scrolledBy: CGPoint(x: 0, y: 300)).map(\.minY) == [308, 1198])
        }
    }
#endif
