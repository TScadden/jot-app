// Native Android execution of the same synthetic exercise. This
// entrypoint is device-QA-only; production never imports it.
import 'package:integration_test/integration_test.dart';
import '../test/user_journey_walkthrough_test.dart' as journey;
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  journey.main();
}
