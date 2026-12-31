/**
 * Interact with the Cordial API.
 */
component singleton accessors="true" {

    property name="apiKey" inject="box:setting:apiKey@cordial-sdk";
    property name="maxConcurrency" inject="box:setting:maxConcurrency@cordial-sdk";
    property name="forceSubscribe" inject="box:setting:forceSubscribe@cordial-sdk";
    property name="hyperClient" inject="CordialHyperClient@cordial-sdk";


    /**
     * Get a contact by email.
     */
    function get(
        required string email
    ) {
        var response = hyperClient
            .new()
            .setMethod( "GET" )
            .setUrl( "/v2/contacts/email:#urlEncodedFormat( arguments.email )#" )
            .send();
        if( !response.isNotFound() && !response.isError() ) {
            return response.json();
        } else if ( response.isNotFound() ){
            return javacast( "null", 0 );
        } else {
            throw( message="Error fetching Cordial Contact: [#response.getStatusCode()#] #response.getStatusText()#", extendedInfo=response.getData() );
        }
    }

    /**
     * Check if a contact exists by email.
     */
    function exists(
        required string email
    ) {
        try {
            var contact = get( email=arguments.email );
            return !isNull( contact );
        } catch( any e ){
            return false;
        }
    }

    /**
     * Create subscriptions for one list and many subscribers.
     */
    function create(
        required array subscribers,
        boolean forceSubscribe = variables.forceSubscribe,
        numeric maxConcurrency = variables.maxConcurrency,
        string listKeys
    ) {
        // verify our emails first
        var normalized = normalizeEmails(
            arguments.subscribers.map( ( sub ) => isSimpleValue( sub ) ? sub : ( sub.email ?: "" ) )
        );

        var result = newAggregateResult( normalized.totalRequested );

        arrayAppend( result.results, normalized.preflightFailures, true );

        if ( !normalized.validEmails.len() ) {
            finalizeResult( result );
            return result;
        }



        var targetListKeys = arguments.listKeys ?: "";
        var shouldForceSubscribe = arguments.forceSubscribe;
        var operationResults = executeInParallel(
            subscribers = subscribers.filter( ( sub ) => normalized.validEmails.contains( isSimpleValue( sub ) ? sub : sub.email ) ),
            concurrencyLimit = normalizeConcurrency( arguments.maxConcurrency ),
            callback = function( required any subscriber ) {
                var payload = buildSubscribePayload(
                    listKeys = targetListKeys,
                    subscriber = subscriber,
                    shouldForceSubscribe = shouldForceSubscribe
                );

                return hyperClient
                    .new()
                    .setMethod( "POST" )
                    .setUrl( "/v2/contacts" )
                    .setBody( payload );
            }
        );

        arrayAppend( result.results, operationResults, true );
        finalizeResult( result );

        return result;
    }

    /**
     * Cancel subscriptions for one list and many subscribers.
     */
    function cancel(
        required string listKey,
        required array subscribers,
        numeric maxConcurrency = variables.maxConcurrency
    ) {
        validateListKey( arguments.listKey );
        validateSubscribersArray( arguments.subscribers );

        var normalized = normalizeEmails( arguments.subscribers );
        var result = newAggregateResult( normalized.totalRequested );

        arrayAppend( result.results, normalized.preflightFailures, true );

        if ( !normalized.validEmails.len() ) {
            finalizeResult( result );
            return result;
        }

        var targetListKey = arguments.listKey;
        var operationResults = executeInParallel(
            subscribers = normalized.validEmails,
            concurrencyLimit = normalizeConcurrency( arguments.maxConcurrency ),
            callback = function( required any subscriberEmail ) {
                var payload = {};
                payload[ targetListKey ] = false;

                return hyperClient
                    .new()
                    .setMethod( "PUT" )
                    .setUrl( "/v2/contacts/email:#urlEncodedFormat( subscriberEmail )#" )
                    .setBody( payload );
            }
        );

        arrayAppend( result.results, operationResults, true );
        finalizeResult( result );

        return result;
    }

    /**
     * Unsubscribe many subscribers from the email channel.
     */
    function unsubscribeAll( required array subscribers, numeric concurrencyLimit = variables.maxConcurrency ) {
        validateSubscribersArray( arguments.subscribers );

        var normalized = normalizeEmails( arguments.subscribers );
        var result = newAggregateResult( normalized.totalRequested );

        arrayAppend( result.results, normalized.preflightFailures, true );

        if ( !normalized.validEmails.len() ) {
            finalizeResult( result );
            return result;
        }

        var operationResults = executeInParallel(
            subscribers = normalized.validEmails,
            concurrencyLimit = normalizeConcurrency( arguments.concurrencyLimit ),
            callback = function( required string subscriberEmail ) {
                return hyperClient
                    .new()
                    .setMethod( "PUT" )
                    .setUrl( "/v2/contacts/email:#urlEncodedFormat( subscriberEmail )#/unsubscribe/email" );
            }
        );

        arrayAppend( result.results, operationResults, true );
        finalizeResult( result );

        return result;
    }

    /**
     * Resubscribe many subscribers to the email channel.
     */
    function resubscribe( required array subscribers, numeric concurrencyLimit = variables.maxConcurrency ) {
        validateSubscribersArray( arguments.subscribers );

        var normalized = normalizeEmails( arguments.subscribers );
        var result = newAggregateResult( normalized.totalRequested );

        arrayAppend( result.results, normalized.preflightFailures, true );

        if ( !normalized.validEmails.len() ) {
            finalizeResult( result );
            return result;
        }

        var operationResults = executeInParallel(
            subscribers = normalized.validEmails,
            concurrencyLimit = normalizeConcurrency( arguments.concurrencyLimit ),
            callback = function( required string subscriberEmail ) {
                return hyperClient
                    .new()
                    .setMethod( "PUT" )
                    .setUrl( "/v2/contacts/email:#urlEncodedFormat( subscriberEmail )#" )
                    .setBody( buildResubscribePayload() );
            }
        );

        arrayAppend( result.results, operationResults, true );
        finalizeResult( result );

        return result;
    }

    private struct function buildSubscribePayload(
        required string listKeys,
        required any subscriber,
        required boolean shouldForceSubscribe
    ) {
        if ( isSimpleValue( arguments.subscriber ) ) {
            arguments.subscriber = { "email": arguments.subscriber };
        }

        var payload = {
            "channels": { "email": { "address": arguments.subscriber.email, "subscribeStatus": "subscribed" } }
        };

        payload.append( arguments.subscriber.filter( ( key, value ) => key != "email" ), false );

        if ( len( arguments.listKeys ) ) {
            listToArray( arguments.listKeys ).each( ( key ) => {
                payload[ key ] = true;
            } );
        }

        if ( arguments.shouldForceSubscribe ) {
            payload.forceSubscribe = true;
        }

        return payload;
    }

    private struct function buildResubscribePayload() {
        return { "forceSubscribe": true, "channels": { "email": { "subscribeStatus": "subscribed" } } };
    }

    private array function executeInParallel(
        required array subscribers,
        required numeric concurrencyLimit,
        required any callback
    ) {
        var allResults = [];
        var batches = chunkArray( arguments.subscribers, arguments.concurrencyLimit );

        for ( var batch in batches ) {
            var asyncQueue = [];
            var asyncSupported = true;
            var fallbackStartIndex = 0;

            for ( var i = 1; i <= batch.len(); i++ ) {
                var subscriber = batch[ i ];
                var req = callback( subscriber );

                try {
                    arrayAppend( asyncQueue, { subscriber: subscriber, future: req.sendAsync() } );
                } catch ( any e ) {
                    if (
                        e.type == "MissingAsyncManager"
                        || findNoCase( "No asyncManager set!", e.message )
                    ) {
                        asyncSupported = false;
                        fallbackStartIndex = i;
                        break;
                    }

                    arrayAppend(
                        allResults,
                        buildErrorResult( subscriber = subscriber, errorMessage = e.message, exceptionType = e.type )
                    );
                }
            }

            if ( asyncSupported ) {
                for ( var pending in asyncQueue ) {
                    arrayAppend( allResults, resolveFutureResult( pending.subscriber, pending.future ) );
                }
                continue;
            }

            // Resolve any already-queued async requests first so they are not re-sent in fallback mode.
            for ( var pending in asyncQueue ) {
                arrayAppend( allResults, resolveFutureResult( pending.subscriber, pending.future ) );
            }

            // Only process the remaining unqueued emails sequentially.
            for ( var i = fallbackStartIndex; i <= batch.len(); i++ ) {
                var subscriber = batch[ i ];
                var req = callback( subscriber );
                arrayAppend( allResults, sendSequential( subscriber, req ) );
            }
        }

        return allResults;
    }

    private struct function resolveFutureResult( required any subscriber, required any future ) {
        try {
            var response = arguments.future.get();
            return buildResponseResult( arguments.subscriber, response );
        } catch ( any e ) {
            return buildErrorResult(
                subscriber = arguments.subscriber,
                errorMessage = e.message,
                exceptionType = e.type
            );
        }
    }

    private struct function sendSequential( required any subscriber, required any req ) {
        try {
            return buildResponseResult( arguments.subscriber, req.send() );
        } catch ( any e ) {
            return buildErrorResult(
                subscriber = arguments.subscriber,
                errorMessage = e.message,
                exceptionType = e.type
            );
        }
    }

    private struct function buildResponseResult( required any subscriber, required any response ) {
        var memento = arguments.response.getMemento();
        memento[ "request" ] = arguments.response
            .getRequest()
            .getMemento(
                excludes = [
                    "authType",
                    "clientCert",
                    "clientCertPassword",
                    "domain",
                    "headers",
                    "password",
                    "username",
                    "workstation"
                ]
            );
        return {
            "subscriber": arguments.subscriber,
            "success": arguments.response.isSuccess(),
            "statusCode": arguments.response.getStatusCode(),
            "response": memento,
            "error": arguments.response.getStatusText(),
            "exceptionType": ""
        };
    }

    private struct function buildErrorResult(
        required any subscriber,
        required string errorMessage,
        string exceptionType = ""
    ) {
        return {
            "subscriber": arguments.subscriber,
            "success": false,
            "statusCode": 0,
            "response": javacast( "null", 0 ),
            "error": arguments.errorMessage,
            "exceptionType": arguments.exceptionType
        };
    }

    private struct function normalizeEmails( required array subscribers ) {
        var validEmails = [];
        var preflightFailures = [];

        for ( var subscriber in arguments.subscribers ) {
            var subscriberEmail = trim( toString( subscriber ) );

            if ( !isValidEmail( subscriberEmail ) ) {
                arrayAppend(
                    preflightFailures,
                    buildErrorResult(
                        subscriber = subscriberEmail,
                        errorMessage = "Subscriber email cannot be blank.",
                        exceptionType = "InvalidSubscriber"
                    )
                );
                continue;
            }

            arrayAppend( validEmails, subscriberEmail );
        }

        return {
            "validEmails": validEmails,
            "preflightFailures": preflightFailures,
            "totalRequested": arguments.subscribers.len()
        };
    }

    private boolean function isValidEmail( required string subscriberEmail ) {
        // Intentionally avoid format validation; Cordial should decide what it accepts.
        return len( arguments.subscriberEmail );
    }

    private numeric function normalizeConcurrency( required numeric value ) {
        return arguments.value > 0 ? int( arguments.value ) : variables.maxConcurrency;
    }

    private array function chunkArray( required array values, required numeric size ) {
        var chunked = [];

        for ( var i = 1; i <= arguments.values.len(); i += arguments.size ) {
            var stop = min( i + arguments.size - 1, arguments.values.len() );
            arrayAppend( chunked, arguments.values.slice( i, stop - i + 1 ) );
        }

        return chunked;
    }

    private struct function newAggregateResult( required numeric total ) {
        return {
            "success": false,
            "total": arguments.total,
            "succeeded": 0,
            "failed": 0,
            "results": []
        };
    }

    private void function finalizeResult( required struct aggregate ) {
        for ( var item in arguments.aggregate.results ) {
            item.success = normalizeSuccessFlag( item.success );

            if ( item.success ) {
                arguments.aggregate.succeeded++;
            } else {
                arguments.aggregate.failed++;
            }
        }

        arguments.aggregate.success = arguments.aggregate.failed == 0;
    }

    private boolean function normalizeSuccessFlag( required any value ) {
        if ( isBoolean( arguments.value ) ) {
            return javacast( "boolean", arguments.value );
        }

        return listFindNoCase( "true,yes,1", trim( toString( arguments.value ) ) ) > 0;
    }

    private void function validateListKey( required string listKey ) {
        if ( !len( trim( arguments.listKey ) ) ) {
            throw( type = "cordial-sdk.InvalidListKey", message = "The listKey argument is required." );
        }
    }

    private void function validateSubscribersArray( required array subscribers ) {
        if ( !arguments.subscribers.len() ) {
            throw( type = "cordial-sdk.InvalidSubscribers", message = "At least one subscriber is required." );
        }
    }

}
