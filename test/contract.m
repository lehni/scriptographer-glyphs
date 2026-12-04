// Runs scriptographer-core's contract tests (tests/contract/*.any.js) in
// script realms, as its README says hosts run them, against its contract
// server, and fails on a test that fails here and isn't on Glyphs' list of
// expected failures, or passes and is. `make contract`, with an optional
// FILTER for the file names, which prints each result.

#import <Cocoa/Cocoa.h>
#import "../src/SGScript.h"
#import "../src/SGRuntime.h"

int main(int argc, char **argv) {
	@autoreleasepool {
		[NSApplication sharedApplication];
		NSString *folder = @(argv[1]);
		NSString *filter = argc > 2 ? @(argv[2]) : @"";
		NSString *listFile = argc > 3 ? @(argv[3]) : nil;
		NSString *node = argc > 4 ? @(argv[4]) : @"node";

		// The contract server, whose first line is its address:
		NSTask *server = [[NSTask alloc] init];
		server.executableURL = [NSURL fileURLWithPath:@"/usr/bin/env"];
		server.arguments = @[node,
				[folder stringByAppendingPathComponent:@"server.mjs"]];
		NSPipe *pipe = [NSPipe pipe];
		server.standardOutput = pipe;
		[server launchAndReturnError:nil];
		NSMutableData *head = [NSMutableData data];
		while (YES) {
			NSData *data = [pipe.fileHandleForReading availableData];
			if (!data.length)
				break;
			[head appendData:data];
			if ([[[NSString alloc] initWithData:head
					encoding:NSUTF8StringEncoding] containsString:@"\n"])
				break;
		}
		NSString *address = [[[NSString alloc] initWithData:head
				encoding:NSUTF8StringEncoding]
				componentsSeparatedByString:@"\n"][0];
		if (!address.length) {
			fprintf(stderr, "contract: no server, is Node 20 or newer there?\n");
			return 1;
		}

		// testharness.js without its wait for a window's load event, as
		// scripts have a DOM:
		NSString *harness = [[NSString stringWithContentsOfFile:[folder
				stringByAppendingPathComponent:@"resources/testharness.js"]
				encoding:NSUTF8StringEncoding error:nil]
				stringByReplacingOccurrencesOfString:
					@"if ('document' in global_scope) {"
				withString:@"if (false) {"];
		// Each result as it comes, so a file that times out still has those
		// that ended:
		NSString *reporter = @"add_result_callback(function(test) {"
			"  print('CONTRACT:' + JSON.stringify(['test', test.name,"
			"      test.status, test.message]))"
			"});"
			"add_completion_callback(function(tests, status) {"
			"  print('CONTRACT:' + JSON.stringify(['done', status.status]))"
			"})";
		NSMutableDictionary<NSString *, NSArray *> *results =
				[NSMutableDictionary dictionary];
		__block BOOL isDone = NO;
		__block NSString *file = nil;
		[SGRuntime sharedRuntime].printHandler = ^(NSString *line) {
			if (![line hasPrefix:@"CONTRACT:"])
				return;
			NSArray *entry = [NSJSONSerialization JSONObjectWithData:
					[[line substringFromIndex:9]
						dataUsingEncoding:NSUTF8StringEncoding]
					options:0 error:nil];
			if ([entry[0] isEqual:@"done"]) {
				isDone = YES;
			} else {
				results[[NSString stringWithFormat:@"%@: %@", file, entry[1]]] =
						@[entry[2], [entry[3] isKindOfClass:[NSString class]]
							? entry[3] : @""];
			}
		};

		NSMutableArray *files = [NSMutableArray array];
		for (NSString *name in [NSFileManager.defaultManager
				contentsOfDirectoryAtPath:folder error:nil]) {
			if ([name hasSuffix:@".any.js"]
					&& (!filter.length || [name containsString:filter]))
				[files addObject:name];
		}
		[files sortUsingSelector:@selector(compare:)];
		for (NSString *name in files) {
			NSString *path = [folder stringByAppendingPathComponent:name];
			file = name;
			isDone = NO;
			// The test file is the script's, so what it starts and imports
			// is found next to it, and its storage is its own:
			SGScript *script = [[SGScript alloc] initWithURL:
					[NSURL fileURLWithPath:path]];
			// In one go, as a script that has nothing to wait for stops once
			// its code has run:
			[script evaluate:[@[
				[NSString stringWithFormat:@"globalThis.CONTRACT = %@", address],
				harness, reporter,
				[NSString stringWithContentsOfFile:path
						encoding:NSUTF8StringEncoding error:nil]
			] componentsJoinedByString:@";\n"]];
			NSDate *end = [NSDate dateWithTimeIntervalSinceNow:10];
			while (!isDone && end.timeIntervalSinceNow > 0) {
				[NSRunLoop.mainRunLoop runUntilDate:
						[NSDate dateWithTimeIntervalSinceNow:0.02]];
			}
			[script stop];
			if (!isDone) {
				results[[NSString stringWithFormat:@"%@: (done)", name]] =
						@[@2, @"timed out after 10 seconds"];
			}
		}
		[server terminate];

		// Statuses as testharness.js has them, 0 a pass:
		NSArray *names = @[@"PASS", @"FAIL", @"TIMEOUT", @"NOTRUN",
				@"PRECONDITION_FAILED"];
		NSSet *expected = [NSSet setWithArray:[[NSString
				stringWithContentsOfFile:listFile encoding:NSUTF8StringEncoding
				error:nil] componentsSeparatedByString:@"\n"]];
		NSUInteger passed = 0, wrong = 0;
		for (NSString *key in [results.allKeys
				sortedArrayUsingSelector:@selector(compare:)]) {
			NSUInteger status = [results[key][0] unsignedIntegerValue];
			BOOL isPass = status == 0;
			passed += isPass;
			if (filter.length) {
				printf("%s %s\n    %s\n", [names[MIN(status, 4)] UTF8String],
						key.UTF8String, [[results[key][1] description] UTF8String]);
			} else if (isPass == [expected containsObject:key]) {
				wrong++;
				printf("%s %s — %s\n", isPass ? "PASSES, listed" : "FAIL",
						key.UTF8String, [[results[key][1] description] UTF8String]);
			}
		}
		printf("contract: %lu of %lu pass\n", (unsigned long)passed,
				(unsigned long)results.count);
		return wrong ? 1 : 0;
	}
}
